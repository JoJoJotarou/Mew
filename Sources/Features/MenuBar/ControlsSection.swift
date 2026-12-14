import DesignSystem
import Profiles
import SwiftUI

/// Three rows in the panel's `icon | title … control` grammar: System Proxy, TUN Mode,
/// and Outbound Mode, plus an optional restrained inline notice when helper approval or
/// takeover errors need attention. Control rows never highlight on hover.
struct ControlsSection: View {
    let model: MenuBarModel

    var body: some View {
        let isTakeoverMutating = model.isSystemProxyBusy || model.isTUNBusy
        VStack(spacing: 0) {
            controlRow(icon: "network") {
                Text("System Proxy", bundle: .module)
            } control: { label in
                takeoverSwitchControl(
                    label: label,
                    isOn: Binding(
                        get: { model.isSystemProxyOn },
                        set: { model.setSystemProxyEnabled($0) }
                    ),
                    isBusy: model.isSystemProxyBusy,
                    isMutating: isTakeoverMutating,
                    isDisabledByCoreState: !model.isCoreRunning && !model.isSystemProxyOn,
                    hint: Text("Route macOS HTTP, HTTPS, and SOCKS traffic through Mew.", bundle: .module),
                    disabledHint: Text("Start the core to enable System Proxy.", bundle: .module)
                )
            }

            controlRow(icon: "shield.lefthalf.filled") {
                Text("TUN Mode", bundle: .module)
            } control: { label in
                takeoverSwitchControl(
                    label: label,
                    isOn: Binding(
                        get: { model.isTUNOn },
                        set: { model.setTUNEnabled($0) }
                    ),
                    isBusy: model.isTUNBusy,
                    isMutating: isTakeoverMutating,
                    isDisabledByCoreState: !model.isCoreRunning && !model.isTUNOn,
                    hint: Text("Capture all device traffic through a virtual network interface.", bundle: .module),
                    disabledHint: Text("Start the core to enable TUN Mode.", bundle: .module)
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

            if let notice = model.takeoverNotice {
                TakeoverNoticeRow(
                    notice: notice,
                    onOpenLoginItems: { model.requestOpenLoginItemsSettings() },
                    onDismiss: { model.dismissTakeoverNotice() }
                )
            }
        }
        .padding(.vertical, Metrics.sectionSpacing)
    }

    private func takeoverSwitchControl(
        label: Text,
        isOn: Binding<Bool>,
        isBusy: Bool,
        isMutating: Bool,
        isDisabledByCoreState: Bool,
        hint: Text,
        disabledHint: Text
    ) -> some View {
        let isDisabled = isMutating || isDisabledByCoreState
        let effectiveHint = isDisabledByCoreState ? disabledHint : hint
        return HStack(spacing: Metrics.columnSpacing) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
            }
            Toggle(isOn: isOn) { label }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(isDisabled)
                .opacity(isDisabledByCoreState ? 0.5 : 1)
                .accessibilityHint(effectiveHint)
        }
        .help(effectiveHint)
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

private struct TakeoverNoticeRow: View {
    let notice: TakeoverNotice
    let onOpenLoginItems: () -> Void
    let onDismiss: () -> Void
    @State private var isActionHovered = false

    private var showsLoginItemsButton: Bool {
        notice == .awaitingHelperApproval || notice == .helperUnavailable
    }

    private var dismissLabel: Text {
        if notice == .awaitingHelperApproval {
            Text("Cancel helper approval", bundle: .module)
        } else {
            Text("Dismiss notice", bundle: .module)
        }
    }

    private var dismissTooltip: Text {
        if notice == .awaitingHelperApproval {
            Text("Cancel waiting for Login Items approval.", bundle: .module)
        } else {
            Text("Dismiss this message.", bundle: .module)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: Metrics.columnSpacing) {
            Image(systemName: notice.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(notice.color)
                .frame(width: Metrics.iconColumn, alignment: .center)
                .accessibilityHidden(true)

            Text(verbatim: notice.localizedMessage)
                .font(Typography.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(verbatim: notice.localizedMessage))

            HStack(spacing: 0) {
                if showsLoginItemsButton {
                    Button(action: onOpenLoginItems) {
                        Text("Login Items…", bundle: .module)
                            .font(Typography.inlineButton)
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background {
                                if isActionHovered {
                                    RoundedRectangle(cornerRadius: Radius.iconButtonWash, style: .continuous)
                                        .fill(Color(nsColor: .secondarySystemFill))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, -2)
                    .onHover { isActionHovered = $0 }
                    .help(Text("Open Login Items in System Settings to approve Mew's helper.", bundle: .module))
                }

                PanelIconButton(
                    systemName: "xmark",
                    label: dismissLabel,
                    tooltip: dismissTooltip,
                    action: onDismiss
                )
                .padding(.trailing, -4)
            }
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 4)
        .padding(.bottom, 2)
    }
}
