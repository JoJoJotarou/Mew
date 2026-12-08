import Foundation
import SettingsFeature
import SwiftUI

/// Every window, menu command and the Settings scene. For multi-window areas that need
/// independent state per window, pass a view that owns `@State` created via a factory on
/// `AppModel`.
public struct AppScenes: Scene {
    /// The main window's id, for `openWindow(id:)`.
    static let mainWindowID = WindowCoordinator.mainWindowID

    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Scene {
        if #available(macOS 15, *) {
            mainWindow
                .defaultLaunchBehavior(.suppressed)
                .restorationBehavior(.disabled)
        }
        Settings {
            SettingsView(model: model.settings)
                .background(SceneWindowReader(windows: model.windows))
        }
        // Before defaultLaunchBehavior, a secondary Window only opens on request.
        // `#available` is required here because `SceneBuilder` rejects plain `if` without it.
        if #available(macOS 14, *), needsLegacyWindowPlacement {
            mainWindow
        }
    }

    private var needsLegacyWindowPlacement: Bool {
        if #available(macOS 15, *) { false } else { true }
    }

    private var mainWindow: some Scene {
        // The scene's title names the window in the Window menu; the title bar shows the
        // page's title instead.
        Window(Text(verbatim: Self.appName), id: Self.mainWindowID) {
            MainWindow(model: model)
                .background(SceneWindowReader(windows: model.windows, preventsRestoration: true))
        }
        .defaultSize(width: 860, height: 520)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: model.updater)
            }
        }
    }

    private static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
    }
}
