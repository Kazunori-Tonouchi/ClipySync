import Foundation
import SystemConfiguration

/// 同期する前の見込み（何も書き換えない）
public struct SyncPreview {
    public var isFirstSync: Bool
    public var localFolderCount: Int
    public var localSnippetCount: Int
    public var remoteDeviceNames: [String]
    public var remoteSnippetCount: Int
    public var localChanges: Int
    /// Clipyに反映される変更
    public var clipyChanges: ApplySummary
    public var conflicts: [ConflictNote]
    public var warnings: [String]
}

/// 同期した結果
public struct SyncReport {
    public var sent: Int
    public var applied: ApplySummary
    public var conflicts: [ConflictNote]
    public var warnings: [String]
    public var clipyRestarted: Bool
    public var remoteDeviceNames: [String]
    public var finishedAt: Date

    public var summary: String {
        var parts: [String] = []
        if sent > 0 { parts.append("このMacの変更 \(sent)件をほかのMacへ送りました") }
        if applied.total > 0 { parts.append("ほかのMacの変更をClipyに反映しました（\(applied.japaneseDescription)）") }
        if parts.isEmpty { return "変更はありませんでした。" }
        return parts.joined(separator: "。") + "。"
    }
}

public final class SyncEngine {
    public let database: ClipyDatabase
    public let syncFolder: SyncFolder
    public let store: LocalStore
    public let clipy: ClipyControlling
    public let deviceName: String
    public var now: () -> Date = Date.init

    public init(database: ClipyDatabase = ClipyDatabase(),
                syncFolder: SyncFolder,
                store: LocalStore = LocalStore(),
                clipy: ClipyControlling = ClipyController(),
                deviceName: String = SyncEngine.computerName()) {
        self.database = database
        self.syncFolder = syncFolder
        self.store = store
        self.clipy = clipy
        self.deviceName = deviceName
    }

    public static func computerName() -> String {
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty { return name }
        return Host.current().localizedName ?? "Mac"
    }

    private func merge(_ snapshot: ClipySnapshot, _ state: LocalState, _ remotes: [DeviceFile]) -> MergeResult {
        Merger.merge(MergeInput(local: snapshot, base: state.base, remotes: remotes,
                                deviceID: state.deviceID, deviceName: deviceName,
                                nowMillis: Int64(now().timeIntervalSince1970 * 1000)))
    }

    /// 同期したら何が起きるかだけを調べる（Clipyにも同期フォルダにも書き込まない）
    public func preview() throws -> SyncPreview {
        let state = try store.loadState(persistNewState: false)
        let (remotes, warnings) = try syncFolder.readRemoteFiles(excluding: state.deviceID)
        let snapshot = try database.readSnapshot()
        let result = merge(snapshot, state, remotes)
        let remoteLive = Set(remotes.flatMap { $0.records.snippets.values.filter { !$0.deleted }.map(\.value.id) })
        return SyncPreview(isFirstSync: state.base == nil,
                           localFolderCount: snapshot.folders.count,
                           localSnippetCount: Merger.dropOrphans(snapshot).snippets.count,
                           remoteDeviceNames: remotes.map(\.deviceName),
                           remoteSnippetCount: remoteLive.count,
                           localChanges: result.localChanges,
                           clipyChanges: ApplySummary.diff(from: Merger.dropOrphans(snapshot), to: result.live),
                           conflicts: result.conflicts,
                           warnings: warnings)
    }

    /// 同期する
    public func sync() throws -> SyncReport {
        var state = try store.loadState()
        try syncFolder.ensureExists()
        let fetched = try syncFolder.readRemoteFiles(excluding: state.deviceID)
        let remotes = fetched.files
        var warnings = fetched.warnings
        var snapshot = try database.readSnapshot()
        var result = merge(snapshot, state, remotes)
        var applied = ApplySummary()
        var restarted = false

        if !result.live.sameContent(as: Merger.dropOrphans(snapshot)) {
            // Clipyを書き換える必要がある: Clipyを終了 → バックアップ → 書き込み → Clipyを起動
            let wasRunning = clipy.isRunning()
            if wasRunning { try clipy.quit(timeout: 15) }
            do {
                let latest = try database.readSnapshot()
                if !latest.sameContent(as: snapshot) {
                    // 終了する直前に編集されていた場合は、最新の中身で統合し直す
                    snapshot = latest
                    result = merge(snapshot, state, remotes)
                }
                try store.saveBackup(snapshot, reason: "同期の前")
                applied = try database.apply(from: snapshot, to: result.live)
            } catch {
                if wasRunning { try? clipy.launch() }
                throw error
            }
            if wasRunning {
                do {
                    try clipy.launch()
                    restarted = true
                } catch {
                    warnings.append("Clipyを起動し直せませんでした。手動で起動してください。")
                }
            }
        }

        let finishedAt = now()
        try syncFolder.write(DeviceFile(deviceID: state.deviceID, deviceName: deviceName,
                                        savedAt: finishedAt, records: result.records))
        state.base = result.records
        state.lastSyncAt = finishedAt
        try store.saveState(state)

        return SyncReport(sent: result.localChanges, applied: applied, conflicts: result.conflicts,
                          warnings: warnings, clipyRestarted: restarted,
                          remoteDeviceNames: remotes.map(\.deviceName), finishedAt: finishedAt)
    }

    /// バックアップの状態にClipyのスニペットを戻す。
    /// 戻した内容は、次の同期でほかのMacにも伝わる。
    @discardableResult
    public func restore(from backupURL: URL) throws -> ApplySummary {
        let target = Merger.dropOrphans(try store.loadBackup(backupURL))
        let wasRunning = clipy.isRunning()
        if wasRunning { try clipy.quit(timeout: 15) }
        defer { if wasRunning { try? clipy.launch() } }
        let current = try database.readSnapshot()
        try store.saveBackup(current, reason: "復元の前")
        return try database.apply(from: current, to: target)
    }

    public var lastSyncAt: Date? {
        (try? store.loadState(persistNewState: false))?.lastSyncAt
    }
}
