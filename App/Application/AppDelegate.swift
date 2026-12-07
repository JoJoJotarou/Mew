import AppKit
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onLaunch: (@MainActor () -> Void)?
    var onReopen: (@MainActor () -> Void)?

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

    func applicationWillTerminate(_ notification: Notification) {
        Log.app.notice("terminating")
    }
}
