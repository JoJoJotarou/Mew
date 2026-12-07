import AppRoot
import Foundation
import Platform
import PlatformLive
import ProfilesLive
import SwiftUI

/// Composition root: the only place that knows the live services.
@main
struct MainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel(services: makeServices())
        _model = State(initialValue: model)
        appDelegate.onLaunch = { model.start() }
    }

    var body: some Scene {
        AppScenes(model: model) { openMainWindow in
            appDelegate.onReopen = openMainWindow
        }
    }
}

/// UI tests launch with UI_TESTING=1 (Debug builds only): mocks only, no system side effects.
private func makeServices() -> AppServices {
    #if DEBUG
        if ProcessInfo.processInfo.environment["UI_TESTING"] == "1" {
            return .mock()
        }
    #endif
    let profileStore = ProfileStore(root: dataRoot())
    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    return AppServices(
        platform: PlatformServices(
            updater: LiveUpdaterService(),
            preferences: LivePreferencesStore(),
            appearance: LiveAppearanceService()
        ),
        subscriptionStore: profileStore,
        subscriptionUpdater: SubscriptionUpdater(store: profileStore, userAgent: "Mew/\(appVersion) clash.meta")
    )
}

/// Where Mew keeps its data: subscriptions now, the core's home later. The app is not
/// sandboxed, so this is the user's own Application Support, not a container.
private func dataRoot() -> URL {
    guard let bundleID = Bundle.main.bundleIdentifier else {
        preconditionFailure("the app bundle has no CFBundleIdentifier")
    }
    return URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory)
}
