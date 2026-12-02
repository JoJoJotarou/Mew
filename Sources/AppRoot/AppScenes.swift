import NotesFeature
import SettingsFeature
import SwiftUI

/// Every window, menu command and the Settings scene. For multi-window areas that need
/// independent state per window, pass a view that owns `@State` created via a factory on
/// `AppModel` (such as `model.makeNotesModel()`).
public struct AppScenes: Scene {
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Scene {
        WindowGroup {
            NotesView(model: model.notes)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: model.updater)
            }
        }
        Settings {
            SettingsView(model: model.settings)
        }
    }
}
