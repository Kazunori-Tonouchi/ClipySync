import Foundation
import SQLite3
import XCTest
@testable import ClipySyncCore

/// テスト用の時計（どのMacの操作も、呼ぶたびに1秒ずつ進む）
final class TestClock {
    private(set) var current = Date(timeIntervalSince1970: 1_800_000_000)
    func tick() -> Date {
        current = current.addingTimeInterval(1)
        return current
    }
}

/// Clipyの終了・起動の代わり
final class MockClipy: ClipyControlling {
    var running = true
    var quitCount = 0
    var launchCount = 0
    var onQuit: (() -> Void)?

    func isRunning() -> Bool { running }
    func quit(timeout: TimeInterval) throws {
        quitCount += 1
        onQuit?()
        running = false
    }
    func launch() throws {
        launchCount += 1
        running = true
    }
}

/// Clipy 1.4.2 と同じ構造のテスト用データベース
final class TestDatabase {
    let url: URL

    init(at url: URL) throws {
        self.url = url
        let schemaURL = Bundle.module.url(forResource: "schema", withExtension: "sql", subdirectory: "Fixtures")!
        let schema = try String(contentsOf: schemaURL, encoding: .utf8)
        try exec("PRAGMA journal_mode = WAL;\n" + schema)
    }

    func exec(_ sql: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw ClipySyncError.sqlite("open") }
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "PRAGMA foreign_keys = ON", nil, nil, nil)
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "?"
            sqlite3_free(err)
            throw ClipySyncError.sqlite(message)
        }
    }

    func scalar(_ sql: String) throws -> String? {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw ClipySyncError.sqlite("open") }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ClipySyncError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    // Clipyで操作したのと同じ変更を加える
    func addFolder(_ id: String, _ title: String, index: Int) throws {
        try exec(#"INSERT INTO snippetFolders (id, title, "index", isEnabled) VALUES ('\#(id)', '\#(title)', \#(index), 1)"#)
    }
    func addSnippet(_ id: String, folder: String, _ title: String, _ content: String, index: Int) throws {
        try exec(#"INSERT INTO snippets (id, folderID, title, content, "index", isEnabled) VALUES ('\#(id)', '\#(folder)', '\#(title)', '\#(content)', \#(index), 1)"#)
    }
    func setContent(_ id: String, _ content: String) throws {
        try exec("UPDATE snippets SET content = '\(content)' WHERE id = '\(id)'")
    }
    func setTitle(_ id: String, _ title: String) throws {
        try exec("UPDATE snippets SET title = '\(title)' WHERE id = '\(id)'")
    }
    func setIndex(_ id: String, _ index: Int) throws {
        try exec(#"UPDATE snippets SET "index" = \#(index) WHERE id = '\#(id)'"#)
    }
    func deleteSnippet(_ id: String) throws {
        try exec("DELETE FROM snippets WHERE id = '\(id)'")
    }
    func deleteFolder(_ id: String) throws {
        try exec("DELETE FROM snippetFolders WHERE id = '\(id)'")  // スニペットも一緒に消える（Clipyと同じ）
    }
}

/// 同期フォルダを共有する、テスト用のMac 1台
final class TestMac {
    let name: String
    let dir: URL
    let db: TestDatabase
    let clipy = MockClipy()
    let engine: SyncEngine
    let store: LocalStore

    init(name: String, root: URL, shared: URL, clock: TestClock) throws {
        self.name = name
        dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try TestDatabase(at: dir.appendingPathComponent("sqlite.db"))
        store = LocalStore(directory: dir.appendingPathComponent("state"))
        engine = SyncEngine(database: ClipyDatabase(url: db.url), syncFolder: SyncFolder(root: shared),
                            store: store, clipy: clipy, deviceName: name)
        engine.now = { clock.tick() }
    }

    @discardableResult
    func sync() throws -> SyncReport { try engine.sync() }

    func snapshot() throws -> ClipySnapshot { try engine.database.readSnapshot() }

    func contents() throws -> Set<String> { Set(try snapshot().snippets.map(\.content)) }

    func content(of id: String) throws -> String? {
        try snapshot().snippets.first { $0.id == id }?.content
    }
}

class SyncTestCase: XCTestCase {
    var root: URL!
    var shared: URL!
    var clock: TestClock!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ClipySyncTests-\(UUID().uuidString)")
        shared = root.appendingPathComponent("iCloud/ClipySync")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        clock = TestClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func makeMac(_ name: String) throws -> TestMac {
        try TestMac(name: name, root: root, shared: shared, clock: clock)
    }

    func deviceFileURL(of mac: TestMac) throws -> URL {
        let id = try mac.store.loadState(persistNewState: false).deviceID
        return shared.appendingPathComponent("devices/\(id).json")
    }

    /// 2台の中身（並び順も含めて）が同じか
    func assertSame(_ a: TestMac, _ b: TestMac, file: StaticString = #filePath, line: UInt = #line) throws {
        let sa = try a.snapshot(), sb = try b.snapshot()
        XCTAssertEqual(sa, sb, "\(a.name) と \(b.name) の中身が違います", file: file, line: line)
    }
}
