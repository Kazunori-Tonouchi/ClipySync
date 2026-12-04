import SwiftUI
import ClipySyncCore

@main
enum Entry {
    static func main() {
        // 動作確認用: 何も書き換えずに、同期したら何が起きるかを表示する
        if CommandLine.arguments.contains("--dry-run") {
            DryRun.run(arguments: CommandLine.arguments)
            return
        }
        ClipySyncApp.main()
    }
}

struct ClipySyncApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.iconName)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button(model.status == .syncing ? "同期中…" : "今すぐ同期") {
            model.syncNow()
        }
        .disabled(model.status == .syncing)
        .keyboardShortcut("s")

        ForEach(model.messageLines, id: \.self) { line in
            Text(line)
        }
        if let last = model.lastSyncAt {
            Text("前回の同期: \(AppModel.format(last))")
        }

        Divider()

        Text("同期フォルダ: \(model.syncFolderDisplay)")
        Button("同期フォルダを開く") { model.openSyncFolder() }
            .disabled(model.syncFolderURL == nil)
        Button("同期フォルダを変更…") { model.chooseSyncFolder() }

        Divider()

        Menu("バックアップから戻す") {
            if model.backups.isEmpty {
                Text("バックアップはまだありません")
            }
            ForEach(Array(model.backups.prefix(15)), id: \.url) { backup in
                Button("\(AppModel.format(backup.date))（スニペット \(backup.snippetCount)件）") {
                    model.restore(backup)
                }
            }
            Divider()
            Button("バックアップフォルダを開く") { model.openBackupsFolder() }
        }
        .disabled(model.status == .syncing)

        Toggle("ログイン時に起動", isOn: Binding(
            get: { model.launchAtLogin },
            set: { model.setLaunchAtLogin($0) }
        ))

        Divider()

        Button("同期アプリを終了") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// `ClipySync --dry-run [--folder <同期フォルダ>]`
/// Clipyのデータを読むだけで、何も書き換えない。件数だけを表示する（スニペットの中身は表示しない）。
enum DryRun {
    static func run(arguments: [String]) {
        var folderURL = UserDefaults.standard.string(forKey: "syncFolderPath").map { URL(fileURLWithPath: $0) }
            ?? SyncFolder.defaultICloudURL
        if let i = arguments.firstIndex(of: "--folder"), i + 1 < arguments.count {
            folderURL = URL(fileURLWithPath: arguments[i + 1])
        }
        guard let folderURL else {
            print("同期フォルダが見つかりません")
            exit(1)
        }
        let engine = SyncEngine(syncFolder: SyncFolder(root: folderURL))
        do {
            let p = try engine.preview()
            print("同期フォルダ: \(folderURL.path)")
            print("このMacの名前: \(engine.deviceName)")
            print("初めての同期: \(p.isFirstSync ? "はい" : "いいえ")")
            print("このMac: フォルダ \(p.localFolderCount)個・スニペット \(p.localSnippetCount)件")
            print("ほかのMac: \(p.remoteDeviceNames.isEmpty ? "なし" : p.remoteDeviceNames.joined(separator: "、"))（スニペット \(p.remoteSnippetCount)件）")
            print("ほかのMacへ送る変更: \(p.localChanges)件")
            print("Clipyへの反映: \(p.clipyChanges.japaneseDescription)")
            for c in p.conflicts { print("注意: \(c.message)") }
            for w in p.warnings { print("注意: \(w)") }
        } catch {
            print("エラー: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            exit(1)
        }
    }
}
