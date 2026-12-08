import DesignSystem
import Profiles
import SwiftUI

/// Three rows in the panel's `icon | title … control` grammar: System Proxy, TUN Mode,
/// and Outbound Mode. Control rows never highlight on hover.
struct ControlsSection: View {
    let model: MenuBarModel

    var body: some View {
        VStack(spacing: 0) {
            controlRow(icon: "network") {
                Text("System Proxy", bundle: .module)
            } control: { label in
                unavailableSwitchControl(
                    label: label,
                    reason: model.systemProxyUnavailableReason
                )
            }

            controlRow(icon: "shield.lefthalf.filled") {
                Text("TUN Mode", bundle: .module)
            } control: { label in
                unavailableSwitchControl(
                    label: label,
                    reason: model.tunUnavailableReason
                )
            }

            controlRow(icon: "arrow.triangle.branch") {
                Text("Outbound Mode", bundle: .module)
            } control: { label in
                let isModeFocused =
                    !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.outboundMode
                PanelSegmentedControl(
                    options: ProxyMode.allCases,
                    selection: Binding(
                        get: { model.outboundMode },
                        set: { model.selectMode($0) }
                    ),
                    accessibilityLabel: label,
                    isKeyboardFocused: isModeFocused,
                    label: Self.modeLabel
                )
                .frame(width: Metrics.segmentedControlWidth)
                .disabled(!model.isCoreRunning)
                .accessibilityHint(
                    Text(
                        "Choose how traffic is routed: by rules, all through a proxy, or all direct.",
                        bundle: .module
                    )
                )
                .help(
                    Text(
                        "Choose how traffic is routed: by rules, all through a proxy, or all direct.",
                        bundle: .module
                    ))
            }
        }
        .padding(.vertical, Metrics.sectionSpacing)
    }

    private func unavailableSwitchControl(
        label: Text,
        reason: String
    ) -> some View {
        HStack(spacing: Metrics.columnSpacing) {
            Text("Unavailable", bundle: .module)
                .font(Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityHidden(true)
            Toggle(isOn: .constant(false)) { label }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .focusable(false)
                .disabled(true)
                .opacity(0.5)
                .accessibilityValue(Text("Unavailable", bundle: .module))
                .accessibilityHint(Text(verbatim: reason))
        }
        .help(Text(verbatim: reason))
    }

    private func controlRow(
        icon: String,
        title: () -> Text,
        @ViewBuilder control: (Text) -> some View
    ) -> some View {
        let label = title()
        return HStack(spacing: Metrics.columnSpacing) {
            RowIcon(systemName: icon)
            label
                .font(Typography.row)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityHidden(true)
            Spacer(minLength: Metrics.columnSpacing)
            control(label)
        }
        .padding(.horizontal, Metrics.gutter)
        .frame(height: Metrics.rowHeight)
    }

    private static func modeLabel(for mode: ProxyMode) -> Text {
        switch mode {
        case .rule: Text("Rule", bundle: .module)
        case .global: Text("Global", bundle: .module)
        case .direct: Text("Direct", bundle: .module)
        }
    }
}
