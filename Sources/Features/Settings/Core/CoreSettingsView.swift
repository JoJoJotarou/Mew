import DesignSystem
import Foundation
import Platform
import Runtime
import SwiftUI

/// The Core tab: runtime status, active profile, listener/controller ports, and logs.
struct CoreSettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        coreStatusIndicator
                        Text(verbatim: CoreStatusText.status(model.coreState))
                            .foregroundStyle(isFailed ? Color(nsColor: Palette.critical) : .secondary)
                            .fixedSize(horizontal: true, vertical: false)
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

                if let profile = activeProfile {
                    HStack(spacing: 12) {
                        Text("Active Profile", bundle: .module)
                            .layoutPriority(1)
                        Spacer(minLength: 8)
                        let profileName = CoreStatusText.profile(profile)
                        Text(verbatim: profileName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(Text(verbatim: profileName))
                    }
                    .accessibilityElement(children: .combine)
                }

                if case .failed(let failure) = model.coreState {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityHidden(true)
                        Text(verbatim: CoreStatusText.failure(failure))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: Palette.critical))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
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
            } header: {
                Text("Ports", bundle: .module)
            }

            Section {
                LabeledContent {
                    Button {
                        model.openLogsFolder()
                    } label: {
                        Text("Open Logs Folder", bundle: .module)
                    }
                } label: {
                    Text("Logs", bundle: .module)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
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

    private var activeProfile: CoreProfileSummary? {
        switch model.coreState {
        case .running(let info): info.profile
        case .starting(let profile, _): profile
        case .stopped, .failed: nil
        }
    }

    private var isStarting: Bool {
        if case .starting = model.coreState { true } else { false }
    }

    private var isFailed: Bool {
        if case .failed = model.coreState { true } else { false }
    }
}

#if DEBUG
    #Preview {
        CoreSettingsView(model: SettingsModel(platform: .mock()))
    }
#endif
