import Platform
import SwiftUI

/// The Settings window: one tab per pane in the toolbar, as in Safari or TextEdit. General
/// is the first; the panel's pane comes from its own feature through `AppRoot`.
public struct SettingsView<PanelPane: View>: View {
    private let model: SettingsModel
    private let panelPane: PanelPane

    public init(model: SettingsModel, @ViewBuilder panelPane: () -> PanelPane) {
        self.model = model
        self.panelPane = panelPane()
    }

    public var body: some View {
        TabView {
            GeneralSettingsView(model: model)
                .tabItem {
                    // `Label(_:systemImage:)` takes a `LocalizedStringKey` and would look in
                    // the main bundle; the bundle goes through `Text` instead.
                    Label {
                        Text("General", bundle: .module)
                    } icon: {
                        Image(systemName: "gearshape")
                    }
                }
            panelPane
                .tabItem {
                    Label {
                        Text("Panel", bundle: .module)
                    } icon: {
                        Image(systemName: "menubar.rectangle")
                    }
                }
        }
    }
}

#if DEBUG
    #Preview {
        SettingsView(model: SettingsModel(platform: .mock())) {
            Text(verbatim: "Panel")
        }
    }
#endif
