import Foundation

private func makeEncoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return e
}

private func makeDecoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
}

// MARK: - 同期フォルダ（iCloud Driveなど、2台で共有するフォルダ）

/// 同期フォルダの中身:
///   <同期フォルダ>/devices/<MacのID>.json   … 各Macが自分のファイルだけを書く
public final class SyncFolder {

    /// iCloud Drive の中の既定の同期フォルダ（iCloud Driveが無ければ nil）
    public static var defaultICloudURL: URL? {
        let cloudDocs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard FileManager.default.fileExists(atPath: cloudDocs.path) else { return nil }
        return cloudDocs.appendingPathComponent("ClipySync")
    }

    public let root: URL
    var devicesDir: URL { root.appendingPathComponent("devices") }

    public init(root: URL) {
        self.root = root
    }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: devicesDir.path)
    }

    public func ensureExists() throws {
        let parent = root.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path) else {
            throw ClipySyncError.syncFolderUnavailable(root.path)
        }
        do {
            try FileManager.default.createDirectory(at: devicesDir, withIntermediateDirectories: true)
        } catch {
            throw ClipySyncError.syncFolderUnavailable(root.path)
        }
    }

    /// ほかのMacの同期ファイルを読む。まだダウンロードされていないものは、ダウンロードを待つ。
    public func readRemoteFiles(excluding deviceID: String, waitForDownload: TimeInterval = 20) throws
        -> (files: [DeviceFile], warnings: [String]) {
        guard exists else { return ([], []) }
        let fm = FileManager.default
        var warnings: [String] = []

        // iCloud Drive のダウンロード待ちの印（.名前.icloud）があれば、ダウンロードを頼む
        var names = Set<String>()
        let entries = (try? fm.contentsOfDirectory(atPath: devicesDir.path)) ?? []
        for entry in entries {
            if entry.hasSuffix(".json"), !entry.hasPrefix(".") {
                names.insert(entry)
            } else if entry.hasPrefix("."), entry.hasSuffix(".json.icloud") {
                let real = String(entry.dropFirst().dropLast(".icloud".count))
                names.insert(real)
                try? fm.startDownloadingUbiquitousItem(at: devicesDir.appendingPathComponent(real))
            }
        }
        names.remove("\(deviceID).json")

        var files: [DeviceFile] = []
        for name in names.sorted() {
            let url = devicesDir.appendingPathComponent(name)
            let deadline = Date().addingTimeInterval(waitForDownload)
            while !fm.fileExists(atPath: url.path) && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.5)
            }
            guard fm.fileExists(atPath: url.path) else {
                warnings.append("ほかのMacの同期データ（\(name)）がまだiCloudからダウンロードされていないため、今回は取り込めませんでした。少し待ってからもう一度同期してください。")
                continue
            }
            let data = try coordinatedRead(url)
            guard let file = try? makeDecoder().decode(DeviceFile.self, from: data) else {
                throw ClipySyncError.remoteFileUnreadable(name)
            }
            guard file.format <= DeviceFile.currentFormat else {
                throw ClipySyncError.unsupportedFormat(file.deviceName)
            }
            if file.deviceID != deviceID {
                files.append(file)
            }
        }
        return (files, warnings)
    }

    public func write(_ file: DeviceFile) throws {
        try ensureExists()
        let data = try makeEncoder().encode(file)
        try coordinatedWrite(data, to: devicesDir.appendingPathComponent("\(file.deviceID).json"))
    }

    private func coordinatedRead(_ url: URL) throws -> Data {
        var coordError: NSError?
        var result: Result<Data, Error> = .failure(ClipySyncError.remoteFileUnreadable(url.lastPathComponent))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let coordError { throw coordError }
        return try result.get()
    }

    private func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            do { try data.write(to: u, options: .atomic) } catch { writeError = error }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }
}

// MARK: - このMacだけに置くもの（前回の同期状態とバックアップ）

public struct BackupInfo: Equatable {
    public var url: URL
    public var date: Date
    public var folderCount: Int
    public var snippetCount: Int
}

private struct BackupFile: Codable {
    var savedAt: Date
    var reason: String
    var snapshot: ClipySnapshot
}

public final class LocalStore {

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipySync")
    }

    public let directory: URL
    var stateURL: URL { directory.appendingPathComponent("state.json") }
    public var backupsDirectory: URL { directory.appendingPathComponent("Backups") }
    let maxBackups: Int

    public init(directory: URL = LocalStore.defaultDirectory, maxBackups: Int = 30) {
        self.directory = directory
        self.maxBackups = maxBackups
    }

    /// 前回の状態を読む。初めてなら、このMacのIDを新しく作る。
    /// persistNewState が true なら、作ったIDをすぐ保存する（同期の途中で失敗してもIDが変わらないように）
    public func loadState(persistNewState: Bool = true) throws -> LocalState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            let state = LocalState(deviceID: UUID().uuidString.lowercased())
            if persistNewState { try saveState(state) }
            return state
        }
        let data = try Data(contentsOf: stateURL)
        return try makeDecoder().decode(LocalState.self, from: data)
    }

    public func saveState(_ state: LocalState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try makeEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    @discardableResult
    public func saveBackup(_ snapshot: ClipySnapshot, reason: String, at date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let url = backupsDirectory.appendingPathComponent("snippets-\(formatter.string(from: date)).json")
        let file = BackupFile(savedAt: date, reason: reason, snapshot: snapshot.sortedByID())
        try makeEncoder().encode(file).write(to: url, options: .atomic)
        pruneBackups()
        return url
    }

    public func listBackups() -> [BackupInfo] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { url -> BackupInfo? in
                guard let data = try? Data(contentsOf: url),
                      let file = try? makeDecoder().decode(BackupFile.self, from: data) else { return nil }
                return BackupInfo(url: url, date: file.savedAt,
                                  folderCount: file.snapshot.folders.count, snippetCount: file.snapshot.snippets.count)
            }
            .sorted { $0.date > $1.date }
    }

    public func loadBackup(_ url: URL) throws -> ClipySnapshot {
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(BackupFile.self, from: data).snapshot
    }

    private func pruneBackups() {
        let all = listBackups()
        guard all.count > maxBackups else { return }
        for old in all.dropFirst(maxBackups) {
            try? FileManager.default.removeItem(at: old.url)
        }
    }
}
