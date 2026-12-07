import DesignSystem
import Foundation
import Platform
import Runtime
import SwiftUI

/// The General tab: appearance, language, core status & ports, and the Updates section.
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
            }

            Section {
                LabeledContent {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        coreStatusSummary
                        Button {
                            model.restartCore()
                        } label: {
                            Text("Restart Core", bundle: .module)
                        }
                        .disabled(isStarting)
                    }
                } label: {
                    Text("Status", bundle: .module)
                }

                portField(
                    text: $model.mixedPortText,
                    prompt: "7890",
                    label: Text("Mixed Port", bundle: .module)
                )

                portField(
                    text: $model.controllerPortText,
                    prompt: "9090",
                    label: Text("Controller Port", bundle: .module)
                )

                LabeledContent {
                    Button {
                        model.applyPorts()
                    } label: {
                        Text("Apply", bundle: .module)
                    }
                    .disabled(!model.hasUnsavedPortChanges)
                } label: {
                    portFooterLabel
                }

                LabeledContent {
                    Button {
                        model.openLogsFolder()
                    } label: {
                        Text("Open Logs Folder", bundle: .module)
                    }
                } label: {
                    Text("Logs", bundle: .module)
                }
            } header: {
                Text("Core", bundle: .module)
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

    @ViewBuilder private var coreStatusSummary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            coreStatusIndicator
            Text(verbatim: CoreStatusText.status(model.coreState))
                .foregroundStyle(isFailed ? Color(nsColor: Palette.critical) : .secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var coreStatusIndicator: some View {
        switch model.coreState {
        case .starting:
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
        case .running:
            Circle()
                .fill(Color(nsColor: Palette.good))
                .frame(width: Metrics.statusDot, height: Metrics.statusDot)
                .accessibilityHidden(true)
        case .stopped, .failed:
            Circle()
                .fill(Color(nsColor: Palette.critical))
                .frame(width: Metrics.statusDot, height: Metrics.statusDot)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var portFooterLabel: some View {
        if let error = model.portValidationError {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(verbatim: CoreStatusText.portValidation(error))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(Color(nsColor: Palette.critical))
        } else {
            Text("Port changes restart the core.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func portField(text: Binding<String>, prompt: String, label: Text) -> some View {
        LabeledContent {
            TextField(text: text, prompt: Text(verbatim: prompt)) {
                label
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(width: 84)
            .onSubmit {
                if model.hasUnsavedPortChanges {
                    model.applyPorts()
                }
            }
        } label: {
            label
        }
    }

    private var isStarting: Bool {
        if case .starting = model.coreState { true } else { false }
    }

    private var isFailed: Bool {
        if case .failed = model.coreState { true } else { false }
    }

    private static func name(of appearance: Appearance) -> Text {
        switch appearance {
        case .system: Text("System", bundle: .module)
        case .light: Text("Light", bundle: .module)
        case .dark: Text("Dark", bundle: .module)
        }
    }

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
