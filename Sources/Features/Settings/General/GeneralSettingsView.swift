import DesignSystem
import Foundation
import KeyboardShortcuts
import Platform
import SwiftUI

/// The General tab: appearance, language, and the Updates section.
struct GeneralSettingsView: View {
    @Bindable var model: SettingsModel
    /// `CFBundleShortVersionString (CFBundleVersion)`, which scripts/dev/build-debug-app.sh writes.
    let version: String
    @Environment(\.openURL) private var openURL

    init(model: SettingsModel, version: String = Self.bundleVersion) {
        self.model = model
        self.version = version
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $model.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { appearance in
                        Self.name(of: appearance).tag(appearance)
                    }
                } label: {
                    Text("Appearance", bundle: .module)
                }
                LabeledContent {
                    HStack {
                        Text(verbatim: model.languageName)
                            .foregroundStyle(.secondary)
                        Button {
                            openLanguageSettings()
                        } label: {
                            Text("Change…", bundle: .module)
                        }
                    }
                } label: {
                    Text("Language", bundle: .module)
                }
                KeyboardShortcuts.Recorder(for: .togglePanel) {
                    Text("Open Panel", bundle: .module)
                }
                Picker(selection: $model.chartStyle) {
                    ForEach(HeroChartStyle.allCases, id: \.self) { style in
                        Self.name(of: style).tag(style)
                    }
                } label: {
                    Text("Traffic Chart", bundle: .module)
                }
                #if DEBUG
                    Picker(selection: $model.heroLayout) {
                        ForEach(HeroTodayLayout.allCases, id: \.self) { layout in
                            Self.name(of: layout).tag(layout)
                        }
                    } label: {
                        Text("Hero Layout (Debug)", bundle: .module)
                    }
                #endif
            }

            Section {
                LabeledContent {
                    HStack {
                        Text(verbatim: version)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        CheckForUpdatesButton(updater: model.updater)
                    }
                } label: {
                    Text("Version", bundle: .module)
                }
                Toggle(
                    isOn: Binding(
                        get: { model.updater.automaticallyChecksForUpdates },
                        set: { model.updater.automaticallyChecksForUpdates = $0 }
                    )
                ) {
                    Text("Automatically check for updates", bundle: .module)
                }
            } header: {
                Text("Updates", bundle: .module)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func name(of appearance: Appearance) -> Text {
        switch appearance {
        case .system: Text("System", bundle: .module)
        case .light: Text("Light", bundle: .module)
        case .dark: Text("Dark", bundle: .module)
        }
    }

    private static func name(of chartStyle: HeroChartStyle) -> Text {
        switch chartStyle {
        case .dotMatrix: Text("Dot Matrix", bundle: .module)
        case .curve: Text("Curve", bundle: .module)
        case .steps: Text("90° Steps", bundle: .module)
        case .pulse: Text("Mirrored Pulse", bundle: .module)
        case .flightArc: Text("Flight Arc", bundle: .module)
        }
    }

    #if DEBUG
        private static func name(of heroLayout: HeroTodayLayout) -> Text {
            switch heroLayout {
            case .sideBySide: Text("Side-by-Side ①", bundle: .module)
            case .todayPrimary: Text("Today Primary ②", bundle: .module)
            case .todayWithBar: Text("Today + Exit Bar ③", bundle: .module)
            }
        }
    #endif

    /// The app's own row in Language & Region › Applications: macOS switches an app's
    /// language there (from the languages `CFBundleLocalizations` lists) and relaunches it.
    private func openLanguageSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")
        else { return }
        openURL(url)
    }

    private static var bundleVersion: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        return "\(version) (\(build))"
    }
}

#if DEBUG
    #Preview {
        GeneralSettingsView(
            model: SettingsModel(platform: .mock()),
            version: "1.2.0 (345)"
        )
    }
#endif
