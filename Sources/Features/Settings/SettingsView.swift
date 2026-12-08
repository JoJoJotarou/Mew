import Platform
import SwiftUI

/// The Settings window: one tab per pane in the toolbar, as in Safari or TextEdit. General
/// is the first; an app's next pane is another tab after it.
public struct SettingsView: View {
    private let model: SettingsModel

    public init(model: SettingsModel) {
        self.model = model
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

            CoreSettingsView(model: model)
                .tabItem {
                    Label {
                        Text("Core", bundle: .module)
                    } icon: {
                        Image(systemName: "cpu")
                    }
                }

            BypassNetworksSettingsView(model: model.bypassNetworks)
                .tabItem {
                    Label {
                        Text("Bypass", bundle: .module)
                    } icon: {
                        Image(systemName: "network.badge.shield.half.filled")
                    }
                }

            AboutSettingsView()
                .tabItem {
                    Label {
                        Text("About", bundle: .module)
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                }
        }
    }
}

#if DEBUG
    #Preview {
        SettingsView(model: SettingsModel(platform: .mock()))
    }
#endif
