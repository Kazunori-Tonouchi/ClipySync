import Foundation

// MARK: - Clipyのデータそのもの

/// Clipyの snippetFolders テーブルの1行
public struct FolderRow: Codable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var index: Int
    public var isEnabled: Bool

    public init(id: String, title: String, index: Int, isEnabled: Bool = true) {
        self.id = id
        self.title = title
        self.index = index
        self.isEnabled = isEnabled
    }
}

/// Clipyの snippets テーブルの1行
public struct SnippetRow: Codable, Equatable, Hashable {
    public var id: String
    public var folderID: String
    public var title: String
    public var content: String
    public var index: Int
    public var isEnabled: Bool

    public init(id: String, folderID: String, title: String, content: String, index: Int, isEnabled: Bool = true) {
        self.id = id
        self.folderID = folderID
        self.title = title
        self.content = content
        self.index = index
        self.isEnabled = isEnabled
    }
}

/// Clipyのスニペット全体（フォルダとスニペット）
public struct ClipySnapshot: Codable, Equatable {
    public var folders: [FolderRow]
    public var snippets: [SnippetRow]

    public init(folders: [FolderRow] = [], snippets: [SnippetRow] = []) {
        self.folders = folders
        self.snippets = snippets
    }

    /// 並び順を無視して、中身が同じかどうか
    public func sameContent(as other: ClipySnapshot) -> Bool {
        Set(folders) == Set(other.folders) && Set(snippets) == Set(other.snippets)
    }

    /// ID順に並べたもの（保存時の差分を安定させるため）
    public func sortedByID() -> ClipySnapshot {
        ClipySnapshot(folders: folders.sorted { $0.id < $1.id },
                      snippets: snippets.sorted { $0.id < $1.id })
    }
}

// MARK: - 同期用の記録

public protocol SyncValue: Codable, Equatable {
    var id: String { get set }
}

extension FolderRow: SyncValue {}
extension SnippetRow: SyncValue {}

/// 1件分の同期記録。中身に加えて「いつ・どのMacで・どの版をもとに」変わったかを持つ。
public struct SyncRecord<Value: SyncValue>: Codable, Equatable {
    public var value: Value
    /// この版が作られた時刻（ミリ秒）。Mac間で新旧を比べるのに使う
    public var stamp: Int64
    /// この版を作ったMacのID
    public var device: String
    /// この版のもとになった版の stamp（新規作成なら 0）
    public var parent: Int64
    /// 削除済みかどうか（削除も他のMacへ伝えるため、記録は残す）
    public var deleted: Bool

    public init(value: Value, stamp: Int64, device: String, parent: Int64, deleted: Bool = false) {
        self.value = value
        self.stamp = stamp
        self.device = device
        self.parent = parent
        self.deleted = deleted
    }

    /// 中身と削除状態が同じか（時刻などは見ない）
    func sameState(as other: SyncRecord<Value>) -> Bool {
        if deleted && other.deleted { return true }
        return deleted == other.deleted && value == other.value
    }

    /// 単純な新旧比較（時刻、同時刻ならMacのIDで決める）
    static func isOlder(_ a: SyncRecord<Value>, than b: SyncRecord<Value>) -> Bool {
        if a.stamp != b.stamp { return a.stamp < b.stamp }
        return a.device < b.device
    }
}

/// フォルダとスニペットの同期記録一式
public struct RecordSet: Codable, Equatable {
    public var folders: [String: SyncRecord<FolderRow>]
    public var snippets: [String: SyncRecord<SnippetRow>]

    public init(folders: [String: SyncRecord<FolderRow>] = [:], snippets: [String: SyncRecord<SnippetRow>] = [:]) {
        self.folders = folders
        self.snippets = snippets
    }

    public static let empty = RecordSet()

    /// 削除済みを除いた、Clipyに入っているべき状態
    public var liveSnapshot: ClipySnapshot {
        ClipySnapshot(
            folders: folders.values.filter { !$0.deleted }.map(\.value),
            snippets: snippets.values.filter { !$0.deleted }.map(\.value)
        ).sortedByID()
    }

    var maxStamp: Int64 {
        max(folders.values.map(\.stamp).max() ?? 0, snippets.values.map(\.stamp).max() ?? 0)
    }
}

/// 同期フォルダに置く、各Mac専用のファイル
public struct DeviceFile: Codable {
    public static let currentFormat = 1

    public var format: Int
    public var app: String
    public var deviceID: String
    public var deviceName: String
    public var savedAt: Date
    public var records: RecordSet

    public init(deviceID: String, deviceName: String, savedAt: Date, records: RecordSet) {
        self.format = Self.currentFormat
        self.app = "ClipySync"
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.savedAt = savedAt
        self.records = records
    }
}

/// このMacだけに保存しておく状態
public struct LocalState: Codable {
    public var deviceID: String
    /// 前回の同期で確定した状態（次回、このMacで何が変わったかを調べる基準）
    public var base: RecordSet?
    public var lastSyncAt: Date?

    public init(deviceID: String, base: RecordSet? = nil, lastSyncAt: Date? = nil) {
        self.deviceID = deviceID
        self.base = base
        self.lastSyncAt = lastSyncAt
    }
}

// MARK: - 結果の報告

public struct ConflictNote: Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public struct ApplySummary: Equatable {
    public var foldersAdded = 0
    public var foldersUpdated = 0
    public var foldersDeleted = 0
    public var snippetsAdded = 0
    public var snippetsUpdated = 0
    public var snippetsDeleted = 0

    public init() {}

    public var total: Int {
        foldersAdded + foldersUpdated + foldersDeleted + snippetsAdded + snippetsUpdated + snippetsDeleted
    }

    public var japaneseDescription: String {
        var parts: [String] = []
        let s = [("追加", snippetsAdded), ("変更", snippetsUpdated), ("削除", snippetsDeleted)]
            .filter { $0.1 > 0 }.map { "\($0.0) \($0.1)件" }
        let f = [("追加", foldersAdded), ("変更", foldersUpdated), ("削除", foldersDeleted)]
            .filter { $0.1 > 0 }.map { "\($0.0) \($0.1)件" }
        if !s.isEmpty { parts.append("スニペット " + s.joined(separator: "・")) }
        if !f.isEmpty { parts.append("フォルダ " + f.joined(separator: "・")) }
        return parts.isEmpty ? "変更なし" : parts.joined(separator: "、")
    }

    /// old から new へ変えるときの件数
    public static func diff(from old: ClipySnapshot, to new: ClipySnapshot) -> ApplySummary {
        var s = ApplySummary()
        let oldF = Dictionary(old.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newF = Dictionary(new.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let oldS = Dictionary(old.snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newS = Dictionary(new.snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, f) in newF {
            if let o = oldF[id] { if o != f { s.foldersUpdated += 1 } } else { s.foldersAdded += 1 }
        }
        s.foldersDeleted = oldF.keys.filter { newF[$0] == nil }.count
        for (id, v) in newS {
            if let o = oldS[id] { if o != v { s.snippetsUpdated += 1 } } else { s.snippetsAdded += 1 }
        }
        s.snippetsDeleted = oldS.keys.filter { newS[$0] == nil }.count
        return s
    }
}

// MARK: - エラー

public enum ClipySyncError: LocalizedError {
    case databaseNotFound(String)
    case sqlite(String)
    case unexpectedSchema(String)
    case databaseChangedDuringSync
    case clipyDidNotQuit
    case clipyNotFound
    case syncFolderNotSet
    case syncFolderUnavailable(String)
    case unsupportedFormat(String)
    case remoteFileUnreadable(String)

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound(let path):
            return "Clipyのデータが見つかりません（\(path)）。Clipy 1.4 以降が入っているか確認してください。"
        case .sqlite(let message):
            return "Clipyのデータの読み書きでエラーが起きました: \(message)"
        case .unexpectedSchema(let detail):
            return "Clipyのデータ形式が想定と違うため、同期を中止しました（何も書き換えていません）。Clipyのバージョンが変わった可能性があります。詳細: \(detail)"
        case .databaseChangedDuringSync:
            return "同期の途中でClipyのスニペットが変更されたため、中止しました。もう一度同期してください。"
        case .clipyDidNotQuit:
            return "Clipyが終了しなかったため、同期を中止しました（何も書き換えていません）。Clipyの画面に確認メッセージが出ていないか見てください。"
        case .clipyNotFound:
            return "Clipyのアプリが見つからないため、起動し直せませんでした。Clipyを手動で起動してください。"
        case .syncFolderNotSet:
            return "同期フォルダが設定されていません。メニューの「同期フォルダを変更…」から選んでください。"
        case .syncFolderUnavailable(let path):
            return "同期フォルダを使えません（\(path)）。iCloud Driveなどが有効か確認してください。"
        case .unsupportedFormat(let name):
            return "「\(name)」の同期データは新しい版の同期アプリで保存されています。このMacの同期アプリも新しい版にしてください。"
        case .remoteFileUnreadable(let name):
            return "ほかのMacの同期データ「\(name)」を読めませんでした。"
        }
    }
}
