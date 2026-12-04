import AppKit
import ServiceManagement
import SwiftUI
import ClipySyncCore

@MainActor
final class AppModel: ObservableObject {
    enum Status { case idle, syncing, success, failure }

    @Published var status: Status = .idle
    @Published var messageLines: [String] = ["まだ同期していません"]
    @Published var lastSyncAt: Date?
    @Published var syncFolderURL: URL?
    @Published var backups: [BackupInfo] = []
    @Published var launchAtLogin = false

    private let store = LocalStore()
    private let folderKey = "syncFolderPath"
    private var resetTask: Task<Void, Never>?

    init() {
        if let path = UserDefaults.standard.string(forKey: folderKey) {
            syncFolderURL = URL(fileURLWithPath: path)
        } else {
            syncFolderURL = SyncFolder.defaultICloudURL
        }
        lastSyncAt = (try? store.loadState(persistNewState: false))?.lastSyncAt
        if lastSyncAt != nil { messageLines = [] }
        refreshBackups()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - 表示用

    var iconName: String {
        switch status {
        case .idle: return "arrow.triangle.2.circlepath"
        case .syncing: return "arrow.triangle.2.circlepath.circle.fill"
        case .success: return "checkmark.circle"
        case .failure: return "exclamationmark.triangle"
        }
    }

    var syncFolderDisplay: String {
        guard let url = syncFolderURL else { return "未設定" }
        let cloudDocs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path
        if url.path.hasPrefix(cloudDocs) {
            return "iCloud Drive" + url.path.dropFirst(cloudDocs.count)
        }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    static func format(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日 H:mm"
        return f.string(from: date)
    }

    // MARK: - 同期

    func syncNow() {
        guard status != .syncing else { return }
        guard let folderURL = syncFolderURL else {
            chooseSyncFolder()
            return
        }
        resetTask?.cancel()
        status = .syncing
        messageLines = ["同期中…"]
        let engine = SyncEngine(syncFolder: SyncFolder(root: folderURL), store: store)
        let isFirst = (try? store.loadState(persistNewState: false))?.base == nil

        Task.detached {
            do {
                if isFirst {
                    let preview = try engine.preview()
                    let ok = await MainActor.run { self.confirmFirstSync(preview) }
                    guard ok else {
                        await MainActor.run {
                            self.status = .idle
                            self.messageLines = ["同期を取りやめました"]
                        }
                        return
                    }
                }
                let report = try engine.sync()
                await MainActor.run { self.finish(report) }
            } catch {
                await MainActor.run { self.fail(error) }
            }
        }
    }

    private func confirmFirstSync(_ p: SyncPreview) -> Bool {
        var text = "このMac: フォルダ \(p.localFolderCount)個・スニペット \(p.localSnippetCount)件\n"
        if p.remoteDeviceNames.isEmpty {
            text += "\n同期フォルダには、まだほかのMacのデータがありません。このMacのスニペットを同期フォルダに保存します。Clipyの中身は変わりません。\n\nもう1台のMacでも同期アプリを起動して「今すぐ同期」を押すと、このMacのスニペットが取り込まれます。"
        } else {
            text += "ほかのMac（\(p.remoteDeviceNames.joined(separator: "、"))）: スニペット \(p.remoteSnippetCount)件\n"
            text += "\n両方のスニペットを1つにまとめます。フォルダ名・タイトル・本文が同じものは重複させません。\n"
            text += "\nこのMacのClipyへの反映: \(p.clipyChanges.japaneseDescription)"
            if p.clipyChanges.total > 0 {
                text += "\n（反映のため、Clipyを一度終了して起動し直します。書き換える前の内容はバックアップします）"
            }
        }
        let alert = NSAlert()
        alert.messageText = "初めての同期です"
        alert.informativeText = text
        alert.addButton(withTitle: "同期する")
        alert.addButton(withTitle: "キャンセル")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func finish(_ report: SyncReport) {
        status = .success
        lastSyncAt = report.finishedAt
        messageLines = report.summary.split(separator: "。").map { $0 + "。" }
        refreshBackups()
        let notes = report.conflicts.map(\.message) + report.warnings
        if !notes.isEmpty {
            showAlert(title: "同期しました（確認してほしいことがあります）",
                      text: notes.map { "・" + $0 }.joined(separator: "\n"))
        }
        resetStatusSoon()
    }

    private func fail(_ error: Error) {
        status = .failure
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        messageLines = ["同期できませんでした"]
        showAlert(title: "同期できませんでした", text: text, style: .warning)
    }

    private func resetStatusSoon() {
        resetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.status == .success { self?.status = .idle }
        }
    }

    // MARK: - 同期フォルダ

    func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "このフォルダを使う"
        panel.message = "2台のMacで共有しているフォルダ（iCloud Drive、Dropbox、Google Driveなど）を選んでください。中に「ClipySync」フォルダを作って使います。2台とも同じフォルダを選んでください。"
        if let current = syncFolderURL { panel.directoryURL = current.deletingLastPathComponent() }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let url = picked.lastPathComponent == "ClipySync" ? picked : picked.appendingPathComponent("ClipySync")
        syncFolderURL = url
        UserDefaults.standard.set(url.path, forKey: folderKey)
    }

    func openSyncFolder() {
        guard let url = syncFolderURL else { return }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    // MARK: - バックアップ

    func refreshBackups() {
        backups = store.listBackups()
    }

    func openBackupsFolder() {
        try? FileManager.default.createDirectory(at: store.backupsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.backupsDirectory)
    }

    func restore(_ backup: BackupInfo) {
        guard status != .syncing, let folderURL = syncFolderURL ?? SyncFolder.defaultICloudURL else { return }
        let alert = NSAlert()
        alert.messageText = "\(Self.format(backup.date)) の状態に戻しますか？"
        alert.informativeText = "Clipyのスニペットを、この時点の内容（フォルダ \(backup.folderCount)個・スニペット \(backup.snippetCount)件）に戻します。\n\nいまの内容もバックアップしてから戻します。Clipyは一度終了して起動し直します。\n\n戻した内容は、次に同期したときにほかのMacにも反映されます。"
        alert.addButton(withTitle: "戻す")
        alert.addButton(withTitle: "キャンセル")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        status = .syncing
        messageLines = ["バックアップから戻しています…"]
        let engine = SyncEngine(syncFolder: SyncFolder(root: folderURL), store: store)
        Task.detached {
            do {
                let summary = try engine.restore(from: backup.url)
                await MainActor.run {
                    self.status = .success
                    self.messageLines = ["バックアップから戻しました（\(summary.japaneseDescription)）。", "ほかのMacに反映するには「今すぐ同期」を押してください。"]
                    self.refreshBackups()
                    self.resetStatusSoon()
                }
            } catch {
                await MainActor.run { self.fail(error) }
            }
        }
    }

    // MARK: - ログイン時に起動

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            showAlert(title: "設定を変更できませんでした", text: error.localizedDescription, style: .warning)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - 補助

    private func showAlert(title: String, text: String, style: NSAlert.Style = .informational) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
