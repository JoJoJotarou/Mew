import MainWindowFeature
import MenuBarFeature
import SettingsFeature
import SwiftUI

public struct AppScenes: Scene {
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
            SettingsView(model: model.settings) {
                PanelSettingsView(model: model.menuBar)
            }
            .background(SceneWindowReader(windows: model.windows))
        }
        // Before defaultLaunchBehavior, a secondary Window only opens on request.
        if #available(macOS 14, *), needsLegacyWindowPlacement {
            mainWindow
        }
    }

    private var needsLegacyWindowPlacement: Bool {
        if #available(macOS 15, *) { false } else { true }
    }

    private var mainWindow: some Scene {
        Window(MainWindowView.windowTitle, id: WindowCoordinator.mainWindowID) {
            MainWindowView(model: model.mainWindow)
                .frame(minWidth: 760, minHeight: 480)
                .background(SceneWindowReader(windows: model.windows, preventsRestoration: true))
        }
        .defaultSize(width: 980, height: 640)
        .windowResizability(.contentMinSize)
    }
}
