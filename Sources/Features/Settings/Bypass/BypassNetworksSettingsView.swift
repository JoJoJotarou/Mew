import AppKit
import DesignSystem
import Foundation
import Platform
import Profiles
import SwiftUI

/// The Bypass tab: detected local VPNs, built-in presets, and custom bypass entries.
struct BypassNetworksSettingsView: View {
    @Bindable var model: BypassNetworksModel
    @State private var expandedPresets: Set<BypassPresetID>

    init(
        model: BypassNetworksModel,
        initiallyExpandedPresets: Set<BypassPresetID> = []
    ) {
        self.model = model
        _expandedPresets = State(initialValue: initiallyExpandedPresets)
    }

    var body: some View {
        Form {
            if !model.detectedVPNs.isEmpty {
                detectedVPNsSection
            }
            presetsSection
            customEntriesSection
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .frame(minHeight: 420, idealHeight: 580, maxHeight: 680)
        .onAppear { model.refreshDetectedVPNs() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshDetectedVPNs()
        }
    }

    // MARK: - Detected VPNs

    private var detectedVPNsSection: some View {
        Section {
            ForEach(model.detectedVPNs) { vpn in
                detectedVPNRow(vpn)
            }
        } header: {
            HStack {
                Text("Detected VPNs", bundle: .module)
                Spacer()
                Button {
                    model.refreshDetectedVPNs()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(Text("Refresh detected VPNs", bundle: .module))
                .accessibilityLabel(Text("Refresh detected VPNs", bundle: .module))
            }
        }
    }

    @ViewBuilder
    private func detectedVPNRow(_ vpn: DetectedVPN) -> some View {
        switch vpn.kind {
        case .knownPreset(let presetID):
            if let preset = BypassPresetID(rawValue: presetID) {
                let isEnabled = model.isPresetEnabled(preset)
                let entries = vpn.suggestedEntries.isEmpty ? preset.allEntries : vpn.suggestedEntries
                HStack(spacing: 10) {
                    if isEnabled {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color(nsColor: Palette.good))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(vpn.name) detected on \(vpn.interfaceName)", bundle: .module)
                        if isEnabled {
                            let presetLabel = Self.presetDisplayName(preset)
                            Text("Protected by \(presetLabel) preset", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else if !entries.isEmpty {
                            Text(verbatim: entries.joined(separator: ", "))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    if !isEnabled {
                        Button {
                            model.enableSuggestedPreset(preset)
                        } label: {
                            enablePresetButtonLabel(preset)
                        }
                    }
                }
            } else {
                unrecognizedSubnetRow(interfaceName: vpn.interfaceName, entries: vpn.suggestedEntries)
            }

        case .unrecognizedSubnet(let interfaceName, let subnets):
            unrecognizedSubnetRow(
                interfaceName: interfaceName,
                entries: vpn.suggestedEntries.isEmpty ? subnets : vpn.suggestedEntries
            )

        case .competingGlobalTUN(let interfaceName):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: Palette.warning))
                    .accessibilityHidden(true)
                Text(
                    "Another VPN on \(interfaceName) may compete with Mew’s TUN routing.",
                    bundle: .module
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func unrecognizedSubnetRow(interfaceName: String, entries: [String]) -> some View {
        let alreadyAdded =
            !entries.isEmpty
            && entries.allSatisfy { model.config.customEntries.contains($0) }
        HStack(spacing: 10) {
            Image(systemName: "network")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("VPN detected on \(interfaceName)", bundle: .module)
                if !entries.isEmpty {
                    Text(verbatim: entries.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if alreadyAdded {
                Label {
                    Text("Added", bundle: .module)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(nsColor: Palette.good))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if !entries.isEmpty {
                Button {
                    model.addSuggestedEntries(entries)
                } label: {
                    Text("Add to Custom Bypass", bundle: .module)
                }
            }
        }
    }

    @ViewBuilder
    private func enablePresetButtonLabel(_ preset: BypassPresetID) -> some View {
        switch preset {
        case .tailscale:
            Text("Enable Tailscale Preset", bundle: .module)
        case .localhost, .lan:
            Text("Enable Preset", bundle: .module)
        }
    }

    // MARK: - Presets

    private var presetsSection: some View {
        Section {
            ForEach(BypassPresetID.allCases) { preset in
                presetRow(preset)
            }
        } header: {
            Text("Presets", bundle: .module)
        } footer: {
            Text(
                "Shared by System Proxy and TUN mode. Domain entries apply to System Proxy; IP and CIDR entries apply to both.",
                bundle: .module
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func presetRow(_ preset: BypassPresetID) -> some View {
        let isExpanded = expandedPresets.contains(preset)
        let title = Self.presetDisplayName(preset)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if isExpanded {
                        expandedPresets.remove(preset)
                    } else {
                        expandedPresets.insert(preset)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Text(verbatim: title)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(
                    isExpanded
                        ? Text("Expanded", bundle: .module)
                        : Text("Collapsed", bundle: .module)
                )

                Toggle(
                    isOn: Binding(
                        get: { model.isPresetEnabled(preset) },
                        set: { model.setPreset(preset, enabled: $0) }
                    )
                ) {
                    Text(verbatim: title)
                }
                .labelsHidden()
                .toggleStyle(.switch)
            }

            if isExpanded {
                presetDetails(for: preset)
                    .padding(.leading, 18)
            }
        }
    }

    @ViewBuilder
    private func presetDetails(for preset: BypassPresetID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !preset.cidrs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("IP & CIDR", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    entryGrid(preset.cidrs)
                }
            }
            if !preset.domains.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Domains", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    entryGrid(preset.domains)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entryGrid(_ entries: [String]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 155), alignment: .leading)],
            alignment: .leading,
            spacing: 4
        ) {
            ForEach(entries, id: \.self) { entry in
                Text(verbatim: entry)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private static func presetDisplayName(_ preset: BypassPresetID) -> String {
        switch preset {
        case .localhost:
            String(localized: "Localhost", bundle: .module)
        case .lan:
            String(localized: "Local Network (LAN)", bundle: .module)
        case .tailscale:
            String(localized: "Tailscale", bundle: .module)
        }
    }

    // MARK: - Custom Entries

    private var customEntriesSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField(
                        text: Binding(
                            get: { model.customEntryDraft },
                            set: { newValue in
                                model.customEntryDraft = newValue
                                model.clearCustomEntryError()
                            }
                        ),
                        prompt: Text("IP, CIDR, or domain (e.g. 10.20.0.0/16, *.corp.local)", bundle: .module)
                    ) {
                        Text("Custom bypass entry", bundle: .module)
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if !trimmedDraft.isEmpty {
                            model.addCustomEntry()
                        }
                    }

                    Button {
                        model.addCustomEntry()
                    } label: {
                        Text("Add", bundle: .module)
                    }
                    .disabled(trimmedDraft.isEmpty)
                }

                if let error = model.customEntryError {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityHidden(true)
                        validationErrorText(error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .foregroundStyle(Color(nsColor: Palette.critical))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isStaticText)
                }
            }

            ForEach(model.config.customEntries, id: \.self) { entry in
                HStack(spacing: 8) {
                    Text(verbatim: entry)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button {
                        model.removeCustomEntry(entry)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(Text("Remove entry", bundle: .module))
                    .accessibilityLabel(Text("Remove entry", bundle: .module))
                }
            }

            if !model.isDefaultConfig {
                HStack {
                    Spacer()
                    Button {
                        model.resetToDefaults()
                    } label: {
                        Text("Reset Defaults", bundle: .module)
                    }
                }
            }
        } header: {
            Text("Custom Entries", bundle: .module)
        }
    }

    private var trimmedDraft: String {
        model.customEntryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private func validationErrorText(_ error: BypassEntryValidationError) -> some View {
        switch error {
        case .empty:
            Text("Enter an IP address, CIDR range, or domain.", bundle: .module)
        case .containsWhitespaceOrControlCharacters:
            Text("Entries cannot contain spaces or control characters.", bundle: .module)
        case .invalidFormat:
            Text("Enter a valid IPv4/IPv6 address, CIDR range, or domain.", bundle: .module)
        case .limitReached(let maxCount):
            Text("You can add up to \(maxCount) custom entries.", bundle: .module)
        }
    }
}

#if DEBUG
    #Preview {
        let detector = MockNetworkInterfaceDetector(vpns: [
            DetectedVPN(
                id: "tailscale:utun4",
                name: "Tailscale",
                interfaceName: "utun4",
                kind: .knownPreset(presetID: "tailscale"),
                suggestedEntries: BypassPresetID.tailscale.allEntries
            ),
            DetectedVPN(
                id: "competing:utun5",
                name: "utun5",
                interfaceName: "utun5",
                kind: .competingGlobalTUN(interfaceName: "utun5"),
                suggestedEntries: []
            ),
        ])
        let model = BypassNetworksModel(preferences: MockPreferencesStore(), networkDetector: detector)
        model.customEntryDraft = "10.20.0.0/16"
        model.addCustomEntry()
        return BypassNetworksSettingsView(model: model, initiallyExpandedPresets: [.lan])
    }
#endif
