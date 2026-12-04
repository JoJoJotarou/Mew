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
        #if DEBUG
            // scripts/dev/bench-panel.sh: mocks only, no status item; quits when done.
            if ProcessInfo.processInfo.environment[PanelBenchmark.environmentKey] == "1" {
                let clock = MockClock()
                let model = AppModel(services: .mock(platform: .mock(clock: clock)))
                let benchmark = PanelBenchmark(model: model.menuBar, clock: clock, stopwatch: LiveClock.make())
                _model = State(initialValue: model)
                appDelegate.onLaunch = {
                    Task { await benchmark.run() }
                }
                return
            }
            // scripts/dev/bench-panel.sh swap: films a flyout swap; quits when done.
            if ProcessInfo.processInfo.environment[PanelBenchmark.environmentKey] == FlyoutSwapCapture.environmentValue
            {
                let model = AppModel(services: .mock(platform: .mock()))
                let capture = FlyoutSwapCapture(model: model.menuBar, stopwatch: LiveClock.make())
                _model = State(initialValue: model)
                appDelegate.onLaunch = {
                    Task { await capture.run() }
                }
                return
            }
        #endif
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
