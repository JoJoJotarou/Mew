import DesignSystem
import SwiftUI

/// Main panel row opening the Global mode node list flyout.
/// Shown only in `.global` outbound mode and dimmed to 50% opacity when the core is not running.
struct GlobalNodeRow: View {
    let model: MenuBarModel

    var body: some View {
        let isOpen = model.activeFlyout?.kind == .global
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.globalNode
        let selection = model.globalSelection
        let latency = model.globalLatency

        Button {
            model.toggleFlyout(
                .global,
                anchorOffset: model.rowAnchor(for: PanelRowID.globalNode)
            )
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "globe")
                Text("Node", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .fixedSize()
                Spacer(minLength: Metrics.columnSpacing)
                if model.isCoreRunning {
                    if let selection {
                        ProxyName.text(selection)
                            .font(Typography.detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    ProxyDelayView(latency: latency)
                }
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen, isFocused: isFocused))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(PanelRowID.globalNode, topOffset: minY)
        }
        .disabled(!model.isCoreRunning)
        .accessibilityLabel(Text("Node", bundle: .module))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(accessibilityValue(isOpen: isOpen, selection: selection, latency: latency))
        .accessibilityHint(Text("Opens global nodes", bundle: .module))
        .help(tooltip(selection: selection))
    }

    private func tooltip(selection: String?) -> Text {
        guard model.isCoreRunning, let selection else {
            return Text("Opens global nodes", bundle: .module)
        }
        return ProxyName.text(selection)
    }

    private func accessibilityValue(isOpen: Bool, selection: String?, latency: ProxyLatency?) -> Text {
        guard model.isCoreRunning else {
            return Text("Unavailable", bundle: .module)
        }
        var parts: [Text] = []
        if let selection {
            parts.append(ProxyName.text(selection))
        }
        if let latency {
            parts.append(latency.label)
        } else {
            parts.append(Text("Untested", bundle: .module))
        }
        if isOpen {
            parts.append(Text("Expanded", bundle: .module))
        }
        guard let first = parts.first else { return Text(verbatim: "") }
        return parts.dropFirst().reduce(first) { $0 + Text(verbatim: ", ") + $1 }
    }
}
