import AppKit

/// Clipyの終了と起動（テストでは差し替える）
public protocol ClipyControlling {
    func isRunning() -> Bool
    func quit(timeout: TimeInterval) throws
    func launch() throws
}

public final class ClipyController: ClipyControlling {
    public static let bundleIdentifier = "com.clipy-app.Clipy"

    public init() {}

    private func runningApps() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
    }

    public func isRunning() -> Bool {
        runningApps().contains { !$0.isTerminated }
    }

    /// 通常の「終了」をお願いして、終わるまで待つ。強制終了はしない。
    public func quit(timeout: TimeInterval = 15) throws {
        let apps = runningApps()
        guard !apps.isEmpty else { return }
        let pids = apps.map(\.processIdentifier)
        for app in apps { app.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pids.allSatisfy({ !Self.processExists($0) }) {
                Thread.sleep(forTimeInterval: 0.3)  // ファイルが閉じられるのを少し待つ
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw ClipySyncError.clipyDidNotQuit
    }

    public func launch() throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleIdentifier) else {
            throw ClipySyncError.clipyNotFound
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        let done = DispatchSemaphore(value: 0)
        var launchError: Error?
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            launchError = error
            done.signal()
        }
        if done.wait(timeout: .now() + 20) == .timedOut {
            throw ClipySyncError.clipyNotFound
        }
        if let launchError { throw launchError }
    }

    static func processExists(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }
}
