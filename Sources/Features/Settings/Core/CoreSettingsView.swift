import AppKit
import DesignSystem
import Foundation
import Platform
import Runtime
import SwiftUI

/// The Core tab: runtime status, active profile, listener/controller ports, GEO data, and logs.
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
                    errorRow(CoreStatusText.failure(failure))
                }
            }

            Section {
                portField(
                    text: $model.mixedPortText,
                    prompt: Text(verbatim: "7890"),
                    label: Text("Mixed Port", bundle: .module)
                )

                portField(
                    text: $model.controllerPortText,
                    prompt: Text("Auto", bundle: .module),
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
                    HStack(spacing: 8) {
                        if model.isUpdatingGeo {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityHidden(true)
                            Text("Updating…", bundle: .module)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            TimelineView(.periodic(from: model.currentDate, by: 60)) { _ in
                                geoTimestampText
                            }
                        }
                        updateGeoButton
                    }
                } label: {
                    Text("Last Updated", bundle: .module)
                }

                if let geoUpdateError = model.geoUpdateError {
                    errorRow(geoUpdateError)
                }
            } header: {
                Text("GEO Data", bundle: .module)
            } footer: {
                Text("Automatically updated every week while the core is running.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        .onAppear {
            model.refreshGeoUpdatedAt()
        }
        .onChange(of: model.coreState) { _, _ in
            model.clearGeoUpdateError()
            model.refreshGeoUpdatedAt()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshGeoUpdatedAt()
        }
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .accessibilityHidden(true)
            Text(verbatim: message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .foregroundStyle(Color(nsColor: Palette.critical))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var geoTimestampText: some View {
        let label = Text(
            verbatim: CoreStatusText.geoUpdatedAt(
                model.geoUpdatedAt,
                now: model.currentDate,
                languageIdentifier: model.languageIdentifier
            )
        )
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)

        if let date = model.geoUpdatedAt {
            label.help(
                Text(
                    verbatim: CoreStatusText.geoUpdatedAtExact(
                        date,
                        languageIdentifier: model.languageIdentifier
                    )
                )
            )
        } else {
            label
        }
    }

    private var updateGeoButton: some View {
        Button {
            model.updateGeoData()
        } label: {
            Text("Update Now", bundle: .module)
        }
        .disabled(!isRunning || model.isUpdatingGeo)
        .help(
            isRunning
                ? Text("Download the latest GEO databases.", bundle: .module)
                : Text("Start the core to update GEO data.", bundle: .module)
        )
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

    private func portField(text: Binding<String>, prompt: Text, label: Text) -> some View {
        LabeledContent {
            TextField(text: text, prompt: prompt) {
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

    private var isRunning: Bool {
        if case .running = model.coreState { true } else { false }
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
