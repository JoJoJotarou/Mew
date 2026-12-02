import AppRoot
import Notes
import NotesLive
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
        _model = State(initialValue: model)
        appDelegate.onLaunch = { model.start() }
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
            appearance: LiveAppearanceService()
        ),
        noteService: LiveNoteService()
    )
}
