import Foundation
import SettingsFeature
import SwiftUI

/// Every window, menu command and the Settings scene. For multi-window areas that need
/// independent state per window, pass a view that owns `@State` created via a factory on
/// `AppModel`.
public struct AppScenes: Scene {
    /// The main window's id, for `openWindow(id:)`.
    static let mainWindowID = "main"

    private let model: AppModel
    private let onRegisterOpenMainWindow: ((@escaping @MainActor () -> Void) -> Void)?

    public init(
        model: AppModel,
        onRegisterOpenMainWindow: ((@escaping @MainActor () -> Void) -> Void)? = nil
    ) {
        self.model = model
        self.onRegisterOpenMainWindow = onRegisterOpenMainWindow
    }

    public var body: some Scene {
        // The scene's title names the window in the Window menu; the title bar shows the
        // page's title instead.
        Window(Text(verbatim: Self.appName), id: Self.mainWindowID) {
            MainWindow(model: model, onRegisterOpenMainWindow: onRegisterOpenMainWindow)
        }
        .defaultSize(width: 860, height: 520)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: model.updater)
            }
        }
        Settings {
            SettingsView(model: model.settings)
        }
    }

    private static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
    }
}
