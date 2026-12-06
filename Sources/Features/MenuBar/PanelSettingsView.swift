import Platform
import SwiftUI

/// Settings › Panel: how the menu-bar panel looks. Writes go to `PreferencesStore`, so an
/// open panel follows at once.
public struct PanelSettingsView: View {
    @Bindable private var model: MenuBarModel

    public init(model: MenuBarModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                Picker(selection: $model.chartStyle) {
                    ForEach(ChartStyle.allCases, id: \.self) { style in
                        PanelAppearanceNames.name(of: style).tag(style)
                    }
                } label: {
                    Text("Chart Style", bundle: .module)
                }
                Picker(selection: $model.material) {
                    ForEach(PanelMaterial.allCases, id: \.self) { material in
                        PanelAppearanceNames.name(of: material).tag(material)
                    }
                } label: {
                    Text("Material", bundle: .module)
                }
                if model.material == .system {
                    Picker(selection: $model.systemMaterial) {
                        ForEach(SystemPanelMaterial.allCases, id: \.self) { material in
                            Text(verbatim: material.rawValue).tag(material)
                        }
                    } label: {
                        Text("System Material", bundle: .module)
                    }
                }
            } header: {
                Text("Appearance", bundle: .module)
            }
            Section {
                Stepper(value: $model.searchHiddenBelow, in: MenuBarModel.searchHiddenBelowRange) {
                    Text("Hide search when fewer than \(model.searchHiddenBelow) nodes", bundle: .module)
                        .monospacedDigit()
                }
            } header: {
                Text("Node Lists", bundle: .module)
            } footer: {
                Text("0 always shows search.", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #if DEBUG
                Section {
                    Picker(selection: $model.scenario) {
                        ForEach(PrototypeScenario.allCases, id: \.self) { scenario in
                            PanelAppearanceNames.name(of: scenario).tag(scenario)
                        }
                    } label: {
                        Text("Prototype State", bundle: .module)
                    }
                    Toggle(isOn: $model.isTunHelperApproved) {
                        Text("TUN Helper Approved", bundle: .module)
                    }
                    Picker(selection: $model.heroTextTreatment) {
                        ForEach(HeroTextTreatment.allCases, id: \.self) { treatment in
                            PanelAppearanceNames.name(of: treatment).tag(treatment)
                        }
                    } label: {
                        Text("Hero Text Area", bundle: .module)
                    }
                } header: {
                    Text("Debug", bundle: .module)
                } footer: {
                    Text(
                        "While the panel is open: ⌘1–⌘5 chart style, ⌥1–⌥5 material (each further ⌥5 the next system material), ⌃1–⌃6 prototype state.",
                        bundle: .module
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            #endif
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Localized names for the Settings pickers.
enum PanelAppearanceNames {
    static func name(of style: ChartStyle) -> Text {
        switch style {
        case .dotMatrix: Text("Dot Matrix", bundle: .module)
        case .curve: Text("Curve", bundle: .module)
        case .step: Text("Step", bundle: .module)
        case .mirroredPulse: Text("Mirrored Pulse", bundle: .module)
        case .flightArc: Text("Flight Arc", bundle: .module)
        }
    }

    static func name(of material: PanelMaterial) -> Text {
        switch material {
        case .solid: Text("Solid", bundle: .module)
        case .frosted: Text("Light Frost", bundle: .module)
        case .gradient: Text("Soft Gradient", bundle: .module)
        case .tinted: Text("Tinted", bundle: .module)
        case .system: Text("System", bundle: .module)
        }
    }

    static func name(of scenario: PrototypeScenario) -> Text {
        switch scenario {
        case .normal: Text("Normal", bundle: .module)
        case .updateAvailable: Text("Update Available", bundle: .module)
        case .portConflict: Text("Port Conflict", bundle: .module)
        case .manyGroups: Text("Many Groups and Subscriptions", bundle: .module)
        case .idle: Text("Idle", bundle: .module)
        #if DEBUG
            case .stress: Text("Stress Test (2000 Nodes)", bundle: .module)
        #endif
        }
    }

    static func name(of treatment: HeroTextTreatment) -> Text {
        switch treatment {
        case .topFade: Text("Top Fade", bundle: .module)
        case .dimUnderText: Text("Top Fade + Dim Under Text", bundle: .module)
        }
    }
}

#if DEBUG
    #Preview {
        PanelSettingsView(model: MenuBarModel(platform: .mock()))
    }
#endif
