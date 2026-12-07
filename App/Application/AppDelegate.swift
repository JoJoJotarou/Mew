import AppKit
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onLaunch: (@MainActor () -> Void)?
    var onReopen: (@MainActor () -> Void)?
    var onTerminate: (@MainActor () async -> Void)?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        Log.app.notice("launched version=\(version, privacy: .public) build=\(build, privacy: .public)")
        onLaunch?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let onReopen else { return true }
        onReopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A second terminate while already stopping exits immediately; core-supervisor ends
        // the core if the graceful stop did not finish in time.
        if isTerminating || onTerminate == nil {
            return .terminateNow
        }
        isTerminating = true
        let terminate = onTerminate
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await terminate?() }
                group.addTask { try? await Task.sleep(for: .seconds(10)) }
                _ = await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Log.app.notice("terminating")
    }
}
