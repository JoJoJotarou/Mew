import AppRoot
import Platform
import PlatformLive
import SwiftUI

/// Composition root: the only place that knows the live services.
@main
struct MainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel(services: makeServices())
        // Built here, installed after launch: the status item is a system side effect.
        let menuBar = MenuBarController(model: model.menuBar)
        _model = State(initialValue: model)
        appDelegate.onLaunch = {
            model.start()
            menuBar.install()
        }
    }

    var body: some Scene {
        AppScenes(model: model)
    }
}

/// UI tests launch with UI_TESTING=1 (Debug builds only): mocks only, no system side effects.
private func makeServices() -> AppServices {
    #if DEBUG
        if ProcessInfo.processInfo.environment["UI_TESTING"] == "1" {
            return .mock()
        }
    #endif
    return AppServices(
        platform: PlatformServices(
            updater: LiveUpdaterService(),
            preferences: LivePreferencesStore(),
            appearance: LiveAppearanceService(),
            clock: LiveClock.make(),
            timeZones: LiveTimeZoneLocationService()
        )
    )
}
