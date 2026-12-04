import Foundation
import CryptoKit

/// 統合に必要な材料
public struct MergeInput {
    /// いまのClipyの中身
    public var local: ClipySnapshot
    /// このMacで前回の同期が終わったときの状態（初回は nil）
    public var base: RecordSet?
    /// ほかのMacの同期ファイル
    public var remotes: [DeviceFile]
    public var deviceID: String
    public var deviceName: String
    public var nowMillis: Int64

    public init(local: ClipySnapshot, base: RecordSet?, remotes: [DeviceFile], deviceID: String, deviceName: String, nowMillis: Int64) {
        self.local = local
        self.base = base
        self.remotes = remotes
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.nowMillis = nowMillis
    }
}

public struct MergeResult {
    /// 統合後の同期記録（このMacの同期ファイルと、次回の基準になる）
    public var records: RecordSet
    /// 統合後にClipyに入っているべき中身
    public var live: ClipySnapshot
    /// このMacで前回から変わっていた件数（ほかのMacへ送る分）
    public var localChanges: Int
    /// 2台で食い違っていたものの報告
    public var conflicts: [ConflictNote]
}

/// 2台（以上）のMacのスニペットを統合する。
///
/// 考え方:
/// - 各スニペット・フォルダに「版」を持たせる（作った時刻 stamp と、もとにした版 parent）。
/// - 片方がもう片方の版をもとに変更していれば、新しいほうを採用する。
/// - どちらも相手の版を知らずに変更していたら（同時編集）、項目ごとに統合する。
///   タイトルか本文が両方で別々に変わっていたら、どちらも失わないよう片方を別のスニペットとして残す。
/// - 古い同期ファイルを読んでしまっても、こちらの版はそれより新しいと分かるので巻き戻らない。
public enum Merger {

    struct Context {
        let stamp: Int64
        let device: String
        let deviceNames: [String: String]
        var conflicts: [ConflictNote] = []
        var extraSnippets: [SyncRecord<SnippetRow>] = []

        func name(of deviceID: String) -> String {
            deviceNames[deviceID] ?? "別のMac"
        }
    }

    public static func merge(_ input: MergeInput) -> MergeResult {
        let remoteSets = input.remotes.map(\.records)
        let maxSeen = max(input.base?.maxStamp ?? 0, remoteSets.map(\.maxStamp).max() ?? 0)
        // このMacの新しい版は、これまでに見たどの版よりも新しい時刻にする
        let stamp = max(input.nowMillis, maxSeen + 1)

        var names: [String: String] = [input.deviceID: input.deviceName]
        for r in input.remotes { names[r.deviceID] = r.deviceName }
        var ctx = Context(stamp: stamp, device: input.deviceID, deviceNames: names)

        var local = dropOrphans(input.local)
        var base = input.base ?? .empty
        if input.base == nil && !remoteSets.isEmpty {
            (local, base) = adoptMatchesOnFirstSync(local: local, remotes: remoteSets)
        }

        let (localFolders, changedFolders) = detectLocalChanges(live: local.folders, base: base.folders, ctx)
        let (localSnippets, changedSnippets) = detectLocalChanges(live: local.snippets, base: base.snippets, ctx)

        var folders = mergeRecords(local: localFolders, base: base.folders,
                                   remotes: remoteSets.map(\.folders), &ctx, resolver: resolveFolder)
        var snippets = mergeRecords(local: localSnippets, base: base.snippets,
                                    remotes: remoteSets.map(\.snippets), &ctx, resolver: resolveSnippet)
        for copy in ctx.extraSnippets where snippets[copy.value.id] == nil {
            snippets[copy.value.id] = copy
        }

        fixOrphans(folders: &folders, snippets: &snippets, &ctx)
        normalizeIndexes(folders: &folders, snippets: &snippets, ctx)

        let records = RecordSet(folders: folders, snippets: snippets)
        return MergeResult(records: records,
                           live: records.liveSnapshot,
                           localChanges: changedFolders.count + changedSnippets.count,
                           conflicts: ctx.conflicts)
    }

    // MARK: - このMacでの変更を見つける

    static func detectLocalChanges<V: SyncValue>(live: [V], base: [String: SyncRecord<V>], _ ctx: Context)
        -> ([String: SyncRecord<V>], Set<String>) {
        var out = base
        var changed = Set<String>()
        var liveIDs = Set<String>()
        for value in live {
            liveIDs.insert(value.id)
            if let b = base[value.id], !b.deleted, b.value == value { continue }
            out[value.id] = SyncRecord(value: value, stamp: ctx.stamp, device: ctx.device,
                                       parent: base[value.id]?.stamp ?? 0)
            changed.insert(value.id)
        }
        for (id, b) in base where !b.deleted && !liveIDs.contains(id) {
            out[id] = SyncRecord(value: b.value, stamp: ctx.stamp, device: ctx.device,
                                 parent: b.stamp, deleted: true)
            changed.insert(id)
        }
        return (out, changed)
    }

    // MARK: - 統合

    typealias Resolver<V: SyncValue> = (_ base: SyncRecord<V>?, _ local: SyncRecord<V>, _ remote: SyncRecord<V>,
                                        _ ctx: inout Context) -> SyncRecord<V>

    static func mergeRecords<V: SyncValue>(local: [String: SyncRecord<V>], base: [String: SyncRecord<V>],
                                           remotes: [[String: SyncRecord<V>]], _ ctx: inout Context,
                                           resolver: Resolver<V>) -> [String: SyncRecord<V>] {
        var ids = Set(local.keys)
        for r in remotes { ids.formUnion(r.keys) }
        var out: [String: SyncRecord<V>] = [:]
        for id in ids.sorted() {
            let remote = remotes.compactMap { $0[id] }.max(by: SyncRecord.isOlder)
            switch (local[id], remote) {
            case (nil, nil):
                break
            case let (l?, nil):
                out[id] = l
            case let (nil, r?):
                out[id] = r
            case let (l?, r?):
                out[id] = decide(base: base[id], local: l, remote: r, &ctx, resolver)
            }
        }
        return out
    }

    static func decide<V: SyncValue>(base: SyncRecord<V>?, local l: SyncRecord<V>, remote r: SyncRecord<V>,
                                     _ ctx: inout Context, _ resolver: Resolver<V>) -> SyncRecord<V> {
        if l.sameState(as: r) { return SyncRecord.isOlder(l, than: r) ? r : l }
        if r.parent >= l.stamp { return r }   // 相手はこちらの版を見たうえで変更した
        if l.parent >= r.stamp { return l }   // こちらは相手の版を見たうえで変更した（相手のファイルが古い場合も含む）
        // お互いに相手を知らずに変更した。前回の基準が両方の共通の元になっている場合だけ、項目ごとの比較に使う
        let ancestor: SyncRecord<V>? = base.flatMap { b in
            (l.parent >= b.stamp && r.parent >= b.stamp && l.stamp != b.stamp) ? b : nil
        }
        return resolver(ancestor, l, r, &ctx)
    }

    /// 2つの版のどちらにも勝つ新しい版を作る
    static func dominating<V: SyncValue>(_ value: V, over a: SyncRecord<V>, _ b: SyncRecord<V>, _ ctx: Context) -> SyncRecord<V> {
        SyncRecord(value: value, stamp: ctx.stamp, device: ctx.device, parent: max(a.stamp, b.stamp))
    }

    /// 項目ごとの統合。片方だけが変えた項目はその値、両方が別々に変えた項目は新しい版の値。
    static func pick<V, T: Equatable>(_ kp: KeyPath<V, T>, ancestor: V?, local: V, remote: V, localIsNewer: Bool)
        -> (value: T, bothChanged: Bool) {
        let lv = local[keyPath: kp], rv = remote[keyPath: kp]
        if lv == rv { return (lv, false) }
        if let a = ancestor {
            let av = a[keyPath: kp]
            if lv == av { return (rv, false) }
            if rv == av { return (lv, false) }
        }
        return (localIsNewer ? lv : rv, true)
    }

    static func resolveFolder(base: SyncRecord<FolderRow>?, local l: SyncRecord<FolderRow>, remote r: SyncRecord<FolderRow>,
                              _ ctx: inout Context) -> SyncRecord<FolderRow> {
        switch (l.deleted, r.deleted) {
        case (true, true):
            return SyncRecord.isOlder(l, than: r) ? r : l
        case (true, false), (false, true):
            // 削除と変更がぶつかったら、変更を残す（中身を失わないため）
            let alive = l.deleted ? r : l
            ctx.conflicts.append(ConflictNote("フォルダ「\(alive.value.title)」は片方のMacで削除されましたが、もう片方で変更されていたため残しました。"))
            return dominating(alive.value, over: l, r, ctx)
        case (false, false):
            let localIsNewer = !SyncRecord.isOlder(l, than: r)
            let ancestor = base?.value
            let title = pick(\FolderRow.title, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let index = pick(\FolderRow.index, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let enabled = pick(\FolderRow.isEnabled, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            if title.bothChanged {
                ctx.conflicts.append(ConflictNote("フォルダ名が2台で別々に変更されていたため、「\(title.value)」にそろえました。"))
            }
            let merged = FolderRow(id: l.value.id, title: title.value, index: index.value, isEnabled: enabled.value)
            return dominating(merged, over: l, r, ctx)
        }
    }

    static func resolveSnippet(base: SyncRecord<SnippetRow>?, local l: SyncRecord<SnippetRow>, remote r: SyncRecord<SnippetRow>,
                               _ ctx: inout Context) -> SyncRecord<SnippetRow> {
        switch (l.deleted, r.deleted) {
        case (true, true):
            return SyncRecord.isOlder(l, than: r) ? r : l
        case (true, false), (false, true):
            let alive = l.deleted ? r : l
            ctx.conflicts.append(ConflictNote("スニペット「\(alive.value.title)」は片方のMacで削除されましたが、もう片方で編集されていたため残しました。"))
            return dominating(alive.value, over: l, r, ctx)
        case (false, false):
            let localIsNewer = !SyncRecord.isOlder(l, than: r)
            let ancestor = base?.value
            let title = pick(\SnippetRow.title, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let content = pick(\SnippetRow.content, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            if title.bothChanged || content.bothChanged {
                // 両方で中身が別々に変わった: 新しい版を残し、古い版は別のスニペットとして残す。
                // どちらのMacで統合しても同じ結果になるよう、コピーのIDと名前は決まった値にする。
                let winner = localIsNewer ? l : r
                let loser = localIsNewer ? r : l
                var copy = loser.value
                copy.id = deterministicUUID("\(loser.value.id)|\(loser.stamp)|\(loser.device)")
                copy.title = loser.value.title + "（競合・\(ctx.name(of: loser.device))）"
                copy.index = loser.value.index + 1
                ctx.extraSnippets.append(SyncRecord(value: copy, stamp: ctx.stamp, device: ctx.device, parent: 0))
                ctx.conflicts.append(ConflictNote("スニペット「\(winner.value.title)」が2台で別々に編集されていました。古いほうの内容を「\(copy.title)」として残しました。"))
                return winner
            }
            let folderID = pick(\SnippetRow.folderID, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let index = pick(\SnippetRow.index, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let enabled = pick(\SnippetRow.isEnabled, ancestor: ancestor, local: l.value, remote: r.value, localIsNewer: localIsNewer)
            let merged = SnippetRow(id: l.value.id, folderID: folderID.value, title: title.value, content: content.value,
                                    index: index.value, isEnabled: enabled.value)
            return dominating(merged, over: l, r, ctx)
        }
    }

    // MARK: - 後始末

    /// フォルダが無いスニペット（Clipyの画面に出ないもの）は対象外にする
    static func dropOrphans(_ s: ClipySnapshot) -> ClipySnapshot {
        let folderIDs = Set(s.folders.map(\.id))
        return ClipySnapshot(folders: s.folders, snippets: s.snippets.filter { folderIDs.contains($0.folderID) })
    }

    /// 残すスニペットが入っているフォルダが削除されていたら、フォルダも残す
    static func fixOrphans(folders: inout [String: SyncRecord<FolderRow>], snippets: inout [String: SyncRecord<SnippetRow>],
                           _ ctx: inout Context) {
        let liveFolderIDs = Set(folders.values.filter { !$0.deleted }.map(\.value.id))
        let orphanFolderIDs = Set(snippets.values.filter { !$0.deleted && !liveFolderIDs.contains($0.value.folderID) }
            .map(\.value.folderID))
        var nextIndex = (folders.values.filter { !$0.deleted }.map(\.value.index).max() ?? -1) + 1
        for folderID in orphanFolderIDs.sorted() {
            if let tomb = folders[folderID] {
                folders[folderID] = SyncRecord(value: tomb.value, stamp: ctx.stamp, device: ctx.device, parent: tomb.stamp)
                ctx.conflicts.append(ConflictNote("フォルダ「\(tomb.value.title)」は削除されていましたが、中のスニペットがほかのMacで追加・編集されていたため残しました。"))
            } else {
                let row = FolderRow(id: folderID, title: "復元したフォルダ", index: nextIndex)
                nextIndex += 1
                folders[folderID] = SyncRecord(value: row, stamp: ctx.stamp, device: ctx.device, parent: 0)
                ctx.conflicts.append(ConflictNote("入っていたフォルダが見つからないスニペットを「復元したフォルダ」に入れました。"))
            }
        }
    }

    /// 並び順の番号を 0, 1, 2, … に振り直す（2台で同じ番号になったときのため）
    static func normalizeIndexes(folders: inout [String: SyncRecord<FolderRow>], snippets: inout [String: SyncRecord<SnippetRow>],
                                 _ ctx: Context) {
        let liveFolders = folders.values.filter { !$0.deleted }
            .sorted { ($0.value.index, $0.value.title, $0.value.id) < ($1.value.index, $1.value.title, $1.value.id) }
        for (i, rec) in liveFolders.enumerated() where rec.value.index != i {
            var v = rec.value
            v.index = i
            folders[v.id] = SyncRecord(value: v, stamp: ctx.stamp, device: ctx.device, parent: rec.stamp)
        }
        let grouped = Dictionary(grouping: snippets.values.filter { !$0.deleted }, by: \.value.folderID)
        for (_, group) in grouped {
            let sorted = group.sorted { ($0.value.index, $0.value.title, $0.value.id) < ($1.value.index, $1.value.title, $1.value.id) }
            for (i, rec) in sorted.enumerated() where rec.value.index != i {
                var v = rec.value
                v.index = i
                snippets[v.id] = SyncRecord(value: v, stamp: ctx.stamp, device: ctx.device, parent: rec.stamp)
            }
        }
    }

    // MARK: - 初回同期

    /// このMacで初めて同期するとき、ほかのMacにすでに同じもの（フォルダ名、タイトル、本文が同じ）があれば、
    /// 同じものとして扱い、重複させない。
    static func adoptMatchesOnFirstSync(local: ClipySnapshot, remotes: [RecordSet]) -> (ClipySnapshot, RecordSet) {
        var remoteFolders: [String: SyncRecord<FolderRow>] = [:]
        var remoteSnippets: [String: SyncRecord<SnippetRow>] = [:]
        for set in remotes {
            for (id, rec) in set.folders where !rec.deleted {
                if let cur = remoteFolders[id], !SyncRecord.isOlder(cur, than: rec) { continue }
                remoteFolders[id] = rec
            }
            for (id, rec) in set.snippets where !rec.deleted {
                if let cur = remoteSnippets[id], !SyncRecord.isOlder(cur, than: rec) { continue }
                remoteSnippets[id] = rec
            }
        }

        var base = RecordSet()
        let localFolderIDs = Set(local.folders.map(\.id))
        var folderMap: [String: String] = [:]
        var usedFolders = Set<String>()
        let candidateFolders = remoteFolders.values
            .filter { !localFolderIDs.contains($0.value.id) }
            .sorted { ($0.value.index, $0.value.id) < ($1.value.index, $1.value.id) }
        for f in local.folders.sorted(by: { ($0.index, $0.id) < ($1.index, $1.id) }) where remoteFolders[f.id] == nil {
            if let match = candidateFolders.first(where: { !usedFolders.contains($0.value.id) && $0.value.title == f.title }) {
                folderMap[f.id] = match.value.id
                usedFolders.insert(match.value.id)
                base.folders[match.value.id] = match
            }
        }

        let folders = local.folders.map { f in folderMap[f.id].flatMap { remoteFolders[$0]?.value } ?? f }
        var snippets = local.snippets.map { s -> SnippetRow in
            var s = s
            if let mapped = folderMap[s.folderID] { s.folderID = mapped }
            return s
        }

        let localSnippetIDs = Set(snippets.map(\.id))
        var usedSnippets = Set<String>()
        let candidateSnippets = remoteSnippets.values
            .filter { !localSnippetIDs.contains($0.value.id) }
            .sorted { ($0.value.index, $0.value.id) < ($1.value.index, $1.value.id) }
        snippets = snippets.map { s in
            guard remoteSnippets[s.id] == nil else { return s }
            if let match = candidateSnippets.first(where: {
                !usedSnippets.contains($0.value.id) && $0.value.folderID == s.folderID
                    && $0.value.title == s.title && $0.value.content == s.content
            }) {
                usedSnippets.insert(match.value.id)
                base.snippets[match.value.id] = match
                return match.value
            }
            return s
        }
        return (ClipySnapshot(folders: folders, snippets: snippets), base)
    }

    // MARK: - 補助

    /// 文字列から決まったUUID（小文字）を作る
    static func deterministicUUID(_ seed: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4),
                     hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
        return parts.map(String.init).joined(separator: "-")
    }
}
