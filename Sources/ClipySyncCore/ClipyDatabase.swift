import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Clipy 1.4 系のデータベース（sqlite.db）のうち、スニペットの部分だけを読み書きする。
/// コピー履歴のテーブルには一切触れない。
public final class ClipyDatabase {

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.clipy-app.Clipy/sqlite.db")
    }

    /// 想定している列（Clipy 1.4.2 で確認）。これと違えば書き込まない
    static let expectedColumns: [String: [String: String]] = [
        "snippetFolders": ["id": "TEXT", "title": "TEXT", "index": "INTEGER", "isEnabled": "INTEGER"],
        "snippets": ["id": "TEXT", "folderID": "TEXT", "title": "TEXT", "content": "TEXT",
                     "index": "INTEGER", "isEnabled": "INTEGER"],
    ]

    public let url: URL

    public init(url: URL = ClipyDatabase.defaultURL) {
        self.url = url
    }

    // MARK: - 公開する操作

    /// スニペットを読む（書き込みはしない）
    public func readSnapshot() throws -> ClipySnapshot {
        let db = try open(readOnly: true)
        defer { sqlite3_close_v2(db) }
        try validateSchema(db)
        return try readRaw(db)
    }

    /// Clipyのスニペットを old の状態から new の状態に書き換える。
    /// 書き換える直前の中身が old と違っていたら、何もせずにエラーにする。
    @discardableResult
    public func apply(from old: ClipySnapshot, to new: ClipySnapshot) throws -> ApplySummary {
        let db = try open(readOnly: false)
        defer { sqlite3_close_v2(db) }
        try validateSchema(db)
        try exec(db, "PRAGMA foreign_keys = ON")
        try exec(db, "BEGIN IMMEDIATE")
        do {
            let current = try readRaw(db)
            guard Merger.dropOrphans(current).sameContent(as: Merger.dropOrphans(old)) else {
                throw ClipySyncError.databaseChangedDuringSync
            }
            let summary = ApplySummary.diff(from: current, to: new)
            try write(db, current: current, new: new)
            try exec(db, "COMMIT")
            return summary
        } catch {
            _ = try? exec(db, "ROLLBACK")
            throw error
        }
    }

    // MARK: - 中身

    private func open(readOnly: Bool) throws -> OpaquePointer {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ClipySyncError.databaseNotFound(url.path)
        }
        var db: OpaquePointer?
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_NOMUTEX
        var rc = sqlite3_open_v2(url.path, &db, flags, nil)
        if rc != SQLITE_OK, readOnly {
            // 読み取り専用で開けない環境（WALの補助ファイルが無いなど）では、読み書きで開いて読むだけにする
            sqlite3_close_v2(db)
            db = nil
            rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
        }
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close_v2(db)
            throw ClipySyncError.sqlite(message)
        }
        sqlite3_busy_timeout(db, 5000)
        return db
    }

    private func validateSchema(_ db: OpaquePointer) throws {
        for (table, expected) in Self.expectedColumns {
            var actual: [String: String] = [:]
            try query(db, "PRAGMA table_info(\"\(table)\")") { stmt in
                let name = String(cString: sqlite3_column_text(stmt, 1))
                let type = String(cString: sqlite3_column_text(stmt, 2)).uppercased()
                actual[name] = type
            }
            if actual.isEmpty {
                throw ClipySyncError.unexpectedSchema("\(table) テーブルがありません")
            }
            if actual != expected {
                let diff = Set(actual.keys).symmetricDifference(expected.keys).sorted().joined(separator: ", ")
                throw ClipySyncError.unexpectedSchema("\(table) の列が違います（\(diff.isEmpty ? "型の違い" : diff)）")
            }
        }
    }

    private func readRaw(_ db: OpaquePointer) throws -> ClipySnapshot {
        var folders: [FolderRow] = []
        try query(db, #"SELECT "id", "title", "index", "isEnabled" FROM "snippetFolders""#) { stmt in
            folders.append(FolderRow(id: text(stmt, 0), title: text(stmt, 1),
                                     index: Int(sqlite3_column_int64(stmt, 2)),
                                     isEnabled: sqlite3_column_int64(stmt, 3) != 0))
        }
        var snippets: [SnippetRow] = []
        try query(db, #"SELECT "id", "folderID", "title", "content", "index", "isEnabled" FROM "snippets""#) { stmt in
            snippets.append(SnippetRow(id: text(stmt, 0), folderID: text(stmt, 1), title: text(stmt, 2),
                                       content: text(stmt, 3), index: Int(sqlite3_column_int64(stmt, 4)),
                                       isEnabled: sqlite3_column_int64(stmt, 5) != 0))
        }
        return ClipySnapshot(folders: folders, snippets: snippets).sortedByID()
    }

    private func write(_ db: OpaquePointer, current: ClipySnapshot, new: ClipySnapshot) throws {
        let curF = Dictionary(current.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let curS = Dictionary(current.snippets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newF = Set(new.folders.map(\.id))
        let newS = Set(new.snippets.map(\.id))

        // 1. フォルダの追加・変更（スニペットより先に）
        for f in new.folders.sorted(by: { $0.index < $1.index }) {
            if let old = curF[f.id] {
                guard old != f else { continue }
                try run(db, #"UPDATE "snippetFolders" SET "title" = ?, "index" = ?, "isEnabled" = ? WHERE "id" = ?"#,
                        [.text(f.title), .int(f.index), .int(f.isEnabled ? 1 : 0), .text(f.id)])
            } else {
                try run(db, #"INSERT INTO "snippetFolders" ("id", "title", "index", "isEnabled") VALUES (?, ?, ?, ?)"#,
                        [.text(f.id), .text(f.title), .int(f.index), .int(f.isEnabled ? 1 : 0)])
            }
        }
        // 2. スニペットの追加・変更
        for s in new.snippets {
            if let old = curS[s.id] {
                guard old != s else { continue }
                try run(db, #"UPDATE "snippets" SET "folderID" = ?, "title" = ?, "content" = ?, "index" = ?, "isEnabled" = ? WHERE "id" = ?"#,
                        [.text(s.folderID), .text(s.title), .text(s.content), .int(s.index), .int(s.isEnabled ? 1 : 0), .text(s.id)])
            } else {
                try run(db, #"INSERT INTO "snippets" ("id", "folderID", "title", "content", "index", "isEnabled") VALUES (?, ?, ?, ?, ?, ?)"#,
                        [.text(s.id), .text(s.folderID), .text(s.title), .text(s.content), .int(s.index), .int(s.isEnabled ? 1 : 0)])
            }
        }
        // 3. スニペットの削除
        for id in curS.keys where !newS.contains(id) {
            try run(db, #"DELETE FROM "snippets" WHERE "id" = ?"#, [.text(id)])
        }
        // 4. フォルダの削除
        for id in curF.keys where !newF.contains(id) {
            try run(db, #"DELETE FROM "snippetFolders" WHERE "id" = ?"#, [.text(id)])
        }
    }

    // MARK: - SQLite の補助

    enum Value {
        case text(String)
        case int(Int)
    }

    private func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, col) else { return "" }
        return String(cString: c)
    }

    private func errorMessage(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw ClipySyncError.sqlite(errorMessage(db))
        }
    }

    private func prepare(_ db: OpaquePointer, _ sql: String, _ values: [Value]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ClipySyncError.sqlite(errorMessage(db))
        }
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case .int(let n): sqlite3_bind_int64(stmt, idx, Int64(n))
            }
        }
        return stmt
    }

    private func query(_ db: OpaquePointer, _ sql: String, _ values: [Value] = [], row: (OpaquePointer) throws -> Void) throws {
        let stmt = try prepare(db, sql, values)
        defer { sqlite3_finalize(stmt) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { try row(stmt); continue }
            if rc == SQLITE_DONE { break }
            throw ClipySyncError.sqlite(errorMessage(db))
        }
    }

    private func run(_ db: OpaquePointer, _ sql: String, _ values: [Value]) throws {
        let stmt = try prepare(db, sql, values)
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw ClipySyncError.sqlite(errorMessage(db))
        }
    }
}
