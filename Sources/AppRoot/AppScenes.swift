import MenuBarFeature
import SettingsFeature
import SwiftUI

/// The app's only scene: Settings. Mew lives in the menu bar; `MenuBarController` owns the
/// status item and its panel, which AppKit hosts outside the scene graph.
public struct AppScenes: Scene {
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Scene {
        Settings {
            SettingsView(model: model.settings) {
                PanelSettingsView(model: model.menuBar)
            }
        }
    }
}
