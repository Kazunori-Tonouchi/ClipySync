import Foundation
import XCTest
@testable import ClipySyncCore

final class SyncTests: SyncTestCase {

    /// A: 定型文フォルダ（s1, s2）と メールフォルダ（s3）
    func seed(_ mac: TestMac) throws {
        try mac.db.addFolder("f1", "定型文", index: 0)
        try mac.db.addFolder("f2", "メール", index: 1)
        try mac.db.addSnippet("s1", folder: "f1", "挨拶", "こんにちは", index: 0)
        try mac.db.addSnippet("s2", folder: "f1", "お礼", "ありがとうございます", index: 1)
        try mac.db.addSnippet("s3", folder: "f2", "署名", "山田", index: 0)
    }

    // MARK: - 基本

    func testFirstSyncThenOtherMacPulls() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)

        let ra = try a.sync()
        XCTAssertEqual(a.clipy.quitCount, 0, "Aは書き換え不要なのでClipyを終了しない")
        XCTAssertEqual(ra.sent, 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try deviceFileURL(of: a).path))

        let rb = try b.sync()
        XCTAssertEqual(rb.applied.snippetsAdded, 3)
        XCTAssertEqual(rb.applied.foldersAdded, 2)
        XCTAssertEqual(b.clipy.quitCount, 1)
        XCTAssertEqual(b.clipy.launchCount, 1)
        XCTAssertTrue(rb.clipyRestarted)
        try assertSame(a, b)

        // Clipyの検索用の索引も更新されている
        XCTAssertEqual(try b.db.scalar("SELECT id FROM snippetSearches WHERE snippetSearches MATCH 'りがとう'"), "s2")

        // もう一度同期しても何も起きない
        let again = try b.sync()
        XCTAssertEqual(again.applied.total, 0)
        XCTAssertEqual(again.sent, 0)
        XCTAssertEqual(b.clipy.quitCount, 1)
        XCTAssertEqual(try a.sync().applied.total, 0)
    }

    func testEditAddDeletePropagate() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.setContent("s1", "こんにちは！")
        try a.db.deleteSnippet("s2")
        try a.db.addSnippet("s4", folder: "f2", "住所", "東京都", index: 1)
        try a.sync()
        let rb = try b.sync()
        XCTAssertEqual(rb.applied.snippetsAdded, 1)
        XCTAssertEqual(rb.applied.snippetsUpdated, 1)
        XCTAssertEqual(rb.applied.snippetsDeleted, 1)
        try assertSame(a, b)

        // 逆方向（B → A）
        try b.db.setTitle("s3", "署名（会社）")
        try b.db.deleteFolder("f1")
        try b.sync()
        try a.sync()
        try assertSame(a, b)
        XCTAssertEqual(try a.snapshot().folders.map(\.title), ["メール"])
        XCTAssertNil(try a.content(of: "s1"))
    }

    func testClipyNotRunningIsNotLaunched() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync()
        b.clipy.running = false
        let rb = try b.sync()
        XCTAssertEqual(b.clipy.quitCount, 0)
        XCTAssertEqual(b.clipy.launchCount, 0)
        XCTAssertFalse(rb.clipyRestarted)
        try assertSame(a, b)
    }

    // MARK: - 初回の重複防止

    func testFirstSyncMatchesSameSnippetsWithoutDuplicates() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        // Bにも同じ内容が別のIDで入っている + B独自のスニペット
        try b.db.addFolder("bf1", "定型文", index: 0)
        try b.db.addSnippet("bs1", folder: "bf1", "挨拶", "こんにちは", index: 0)
        try b.db.addSnippet("bs9", folder: "bf1", "B専用", "Bだけ", index: 1)

        try a.sync()
        try b.sync()
        try a.sync()
        try assertSame(a, b)

        let snap = try a.snapshot()
        XCTAssertEqual(snap.folders.count, 2, "定型文フォルダは1つにまとまる")
        XCTAssertEqual(snap.snippets.filter { $0.content == "こんにちは" }.count, 1, "同じスニペットは重複しない")
        XCTAssertTrue(try a.contents().contains("Bだけ"))
        XCTAssertEqual(snap.snippets.count, 4)
    }

    // MARK: - 2台での食い違い

    func testConcurrentContentEditKeepsBoth() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.setContent("s1", "Aで編集")
        try b.db.setContent("s1", "Bで編集")
        try a.sync()
        let rb = try b.sync()
        XCTAssertFalse(rb.conflicts.isEmpty)
        try a.sync()
        try assertSame(a, b)

        let contents = try a.contents()
        XCTAssertTrue(contents.contains("Aで編集"))
        XCTAssertTrue(contents.contains("Bで編集"))
        XCTAssertTrue(try a.snapshot().snippets.contains { $0.title.contains("競合") })

        // そのあとは落ち着く
        XCTAssertEqual(try b.sync().applied.total, 0)
        XCTAssertEqual(try a.sync().applied.total, 0)
    }

    func testDifferentFieldsMergeWithoutConflict() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.setTitle("s1", "挨拶（丁寧）")   // Aはタイトルを変更
        try b.db.setContent("s1", "こんにちは。")  // Bは本文を変更
        try a.sync()
        let rb = try b.sync()
        try a.sync()
        try assertSame(a, b)
        XCTAssertTrue(rb.conflicts.isEmpty)
        let s1 = try a.snapshot().snippets.first { $0.id == "s1" }
        XCTAssertEqual(s1?.title, "挨拶（丁寧）")
        XCTAssertEqual(s1?.content, "こんにちは。")
        XCTAssertEqual(try a.snapshot().snippets.count, 3)
    }

    func testDeleteVersusEditKeepsEdit() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.deleteSnippet("s1")
        try b.db.setContent("s1", "Bで編集")
        try a.sync()
        try b.sync()
        try a.sync()
        try assertSame(a, b)
        XCTAssertEqual(try a.content(of: "s1"), "Bで編集")
    }

    func testFolderDeletedWhileOtherMacAddsSnippet() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.deleteFolder("f2")
        try b.db.addSnippet("s5", folder: "f2", "新規", "Bで追加", index: 1)
        try a.sync()
        try b.sync()
        try a.sync()
        try assertSame(a, b)
        let snap = try a.snapshot()
        XCTAssertTrue(snap.folders.contains { $0.id == "f2" }, "新しいスニペットが入ったフォルダは残る")
        XCTAssertNotNil(try a.content(of: "s5"))
        XCTAssertNil(try a.content(of: "s3"), "削除されたフォルダの元のスニペットは消える")
    }

    // MARK: - iCloudの反映が遅れた場合

    func testStaleRemoteFileDoesNotRevertNewerChange() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.setContent("s1", "版1")
        try a.sync(); try b.sync()
        let bFile = try deviceFileURL(of: b)
        let oldB = try Data(contentsOf: bFile)   // 「版1」を持つBのファイル

        try a.db.setContent("s1", "版2")
        try a.sync(); try b.sync()

        // Aのところに、古いBのファイルが届いた（または新しいものがまだ届いていない）
        try oldB.write(to: bFile)
        try a.sync()
        XCTAssertEqual(try a.content(of: "s1"), "版2", "古いファイルで巻き戻らない")
    }

    func testLateArrivingConcurrentEditIsNotLost() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()
        let bFile = try deviceFileURL(of: b)
        let beforeB = try Data(contentsOf: bFile)

        try b.db.setContent("s1", "Bで編集")
        try b.sync()
        let newB = try Data(contentsOf: bFile)
        try beforeB.write(to: bFile)          // Bの新しいファイルがまだAに届いていない

        try a.db.setContent("s1", "Aで編集")
        try a.sync()

        try newB.write(to: bFile)             // 遅れて届いた
        try a.sync()
        try b.sync()
        try a.sync()
        try assertSame(a, b)
        let contents = try a.contents()
        XCTAssertTrue(contents.contains("Aで編集"))
        XCTAssertTrue(contents.contains("Bで編集"))
    }

    // MARK: - 並び順

    func testIndexesAreRenumbered() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync(); try b.sync()

        try a.db.addSnippet("sa", folder: "f1", "A追加", "A", index: 2)
        try b.db.addSnippet("sb", folder: "f1", "B追加", "B", index: 2)
        try a.sync(); try b.sync(); try a.sync()
        try assertSame(a, b)
        let indexes = try a.snapshot().snippets.filter { $0.folderID == "f1" }.map(\.index).sorted()
        XCTAssertEqual(indexes, [0, 1, 2, 3])
    }

    // MARK: - 安全装置

    func testUnexpectedSchemaStopsWithoutWriting() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync()
        try b.db.exec("ALTER TABLE snippets ADD COLUMN extra TEXT")
        XCTAssertThrowsError(try b.sync()) { error in
            guard case ClipySyncError.unexpectedSchema = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(b.clipy.quitCount, 0)
        XCTAssertEqual(try b.db.scalar("SELECT count(*) FROM snippets"), "0", "何も書き込まれていない")
        XCTAssertTrue(b.store.listBackups().isEmpty)
    }

    func testEditJustBeforeQuitIsMergedAgain() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try a.sync()
        // Clipyが終了する直前に、Bでスニペットが追加された
        b.clipy.onQuit = { try? b.db.exec(#"INSERT INTO snippetFolders (id, title, "index", isEnabled) VALUES ('bx', '直前', 5, 1)"#) }
        try b.sync()
        b.clipy.onQuit = nil
        XCTAssertTrue(try b.snapshot().folders.contains { $0.id == "bx" })
        try a.sync()
        try assertSame(a, b)
    }

    func testBackupBeforeWriteAndRestore() throws {
        let a = try makeMac("Mac A"), b = try makeMac("Mac B")
        try seed(a)
        try b.db.addFolder("bf", "Bのフォルダ", index: 0)
        try b.db.addSnippet("bs", folder: "bf", "B", "Bの中身", index: 0)
        let before = try b.snapshot()

        try a.sync()
        try b.sync()
        let backups = b.store.listBackups()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try b.store.loadBackup(backups[0].url), before)

        try b.engine.restore(from: backups[0].url)
        XCTAssertEqual(try b.snapshot(), before)
        XCTAssertEqual(b.store.listBackups().count, 2, "戻す前の状態もバックアップされる")
    }

    // MARK: - ランダムな操作でも2台がそろうか

    func testRandomOperationsConverge() throws {
        var rng = SeededRandom(seed: 42)
        for round in 0..<30 {
            try? FileManager.default.removeItem(at: shared)
            let a = try TestMac(name: "A\(round)", root: root, shared: shared, clock: clock)
            let b = try TestMac(name: "B\(round)", root: root, shared: shared, clock: clock)
            try seed(a)
            try a.sync(); try b.sync()
            var counter = 0
            for _ in 0..<12 {
                let mac = Bool.random(using: &rng) ? a : b
                try randomEdit(mac, &rng, &counter)
                if Int.random(in: 0..<3, using: &rng) == 0 { try (Bool.random(using: &rng) ? a : b).sync() }
            }
            // 何回か同期すれば、2台がそろって落ち着く
            try a.sync(); try b.sync(); try a.sync(); try b.sync()
            try assertSame(a, b)
            XCTAssertEqual(try a.sync().applied.total, 0, "round \(round)")
            XCTAssertEqual(try b.sync().applied.total, 0, "round \(round)")
        }
    }

    private func randomEdit(_ mac: TestMac, _ rng: inout SeededRandom, _ counter: inout Int) throws {
        let snap = try mac.snapshot()
        counter += 1
        switch Int.random(in: 0..<6, using: &rng) {
        case 0:
            if let f = snap.folders.randomElement(using: &rng) {
                try mac.db.addSnippet("\(mac.name)-n\(counter)", folder: f.id, "新\(counter)", "本文\(counter)", index: Int.random(in: 0..<4, using: &rng))
            }
        case 1:
            if let s = snap.snippets.randomElement(using: &rng) { try mac.db.setContent(s.id, "\(mac.name)編集\(counter)") }
        case 2:
            if let s = snap.snippets.randomElement(using: &rng) { try mac.db.setTitle(s.id, "\(mac.name)題\(counter)") }
        case 3:
            if let s = snap.snippets.randomElement(using: &rng) { try mac.db.deleteSnippet(s.id) }
        case 4:
            if let s = snap.snippets.randomElement(using: &rng) { try mac.db.setIndex(s.id, Int.random(in: 0..<5, using: &rng)) }
        default:
            if snap.folders.count > 1, Int.random(in: 0..<3, using: &rng) == 0, let f = snap.folders.randomElement(using: &rng) {
                try mac.db.deleteFolder(f.id)
            } else {
                try mac.db.addFolder("\(mac.name)-f\(counter)", "フォルダ\(counter)", index: snap.folders.count)
            }
        }
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
