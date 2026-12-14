import AppKit
import AppRoot
import Foundation
import Helper
import MihomoLive
import OSLog
import Platform
import PlatformLive
import ProfilesLive
import RuntimeLive
import SwiftUI

/// Composition root: the only place that knows the live services.
@main
struct MainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var model: AppModel
    private let menuBar: MenuBarController

    init() {
        let model = AppModel(services: makeServices())
        let menuBar = MenuBarController(model: model)
        _model = State(initialValue: model)
        self.menuBar = menuBar
        appDelegate.onLaunch = {
            model.start()
            menuBar.install()
        }
        appDelegate.onTerminate = { await model.stop() }
    }

    var body: some Scene {
        let openMain: @MainActor () -> Void = { [model, openWindow] in
            model.windows.present { openWindow(id: WindowCoordinator.mainWindowID) }
        }
        let openSettingsWindow: @MainActor () -> Void = { [model, openSettings] in
            model.windows.present { openSettings() }
        }
        appDelegate.onReopen = openMain
        model.registerWindowActions(openMainWindow: openMain, openSettings: openSettingsWindow)
        return AppScenes(model: model)
    }
}

/// UI tests launch with UI_TESTING=1 (Debug builds only): mocks only, no system side effects.
private func makeServices() -> AppServices {
    #if DEBUG
        if ProcessInfo.processInfo.environment["UI_TESTING"] == "1" {
            return .mock()
        }
    #endif
    let root = dataRoot()
    let profileStore = ProfileStore(root: root)
    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    let bundle: RuntimeBundle
    do {
        bundle = try RuntimeBundle(bundle: .main, dataRoot: root)
    } catch {
        preconditionFailure("the app bundle has no MewCoreVersion: \(error)")
    }
    let helperClient = LiveHelperClient()
    let coreProcess = bundle.makeHybridProcess(helperClient: helperClient) { port, secret in
        LiveMihomoClient(port: port, secret: secret)
    }
    return AppServices(
        platform: PlatformServices(
            updater: LiveUpdaterService(),
            preferences: LivePreferencesStore(),
            appearance: LiveAppearanceService(),
            launchAtLogin: LiveLaunchAtLoginService(),
            notifications: LiveNotificationService(),
            lifecycle: LiveSystemLifecycleMonitor(),
            systemSettings: LiveSystemSettingsMonitor(),
            clock: LiveClock(),
            now: LiveClock.currentDate,
            tunVerifier: LiveTUNVerifier(),
            networkDetector: LiveNetworkInterfaceDetector()
        ),
        subscriptionStore: profileStore,
        subscriptionUpdater: SubscriptionUpdater(store: profileStore, userAgent: "Mew/\(appVersion) clash.meta"),
        coreProcess: coreProcess,
        helperClient: helperClient,
        systemProxyMonitor: LiveSystemProxyMonitor(),
        trafficLedgerStore: LiveTrafficLedgerStore(root: root),
        openLogsFolder: {
            if coreProcess.isUsingHelperBackend,
                FileManager.default.isReadableFile(atPath: HelperPaths.logsDirectory.path)
            {
                if !NSWorkspace.shared.open(HelperPaths.logsDirectory) {
                    Log.app.error(
                        "opening helper logs folder failed at \(HelperPaths.logsDirectory.path, privacy: .private)"
                    )
                }
            } else {
                openDirectory(bundle.logsDirectory)
            }
        },
        geoUpdatedAt: { bundle.geoUpdatedAt() },
        copyToPasteboard: AppServices.systemPasteboardCopy
    )
}

private func openDirectory(_ url: URL) {
    do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
        Log.app.error(
            "creating logs folder failed at \(url.path, privacy: .private): \(String(describing: error), privacy: .private)"
        )
        return
    }
    if !NSWorkspace.shared.open(url) {
        Log.app.error("opening logs folder failed at \(url.path, privacy: .private)")
    }
}

/// Where Mew keeps its data: subscriptions and the core's home. The app is not sandboxed,
/// so this is the user's own Application Support, not a container.
private func dataRoot() -> URL {
    guard let bundleID = Bundle.main.bundleIdentifier else {
        preconditionFailure("the app bundle has no CFBundleIdentifier")
    }
    return URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory)
}
