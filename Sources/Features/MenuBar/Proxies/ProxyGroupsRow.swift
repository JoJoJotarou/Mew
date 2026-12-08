import DesignSystem
import SwiftUI

/// Main panel row opening the Proxy Groups flyout.
/// Hidden in `.direct` mode and dimmed to 50% opacity when the core is not running.
struct ProxyGroupsRow: View {
    let model: MenuBarModel

    var body: some View {
        let isOpen = model.activeFlyout?.kind == .groups
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.groups
        let groupCount = model.proxyGroups.count

        Button {
            model.toggleFlyout(
                .groups(selectedGroup: nil),
                anchorOffset: model.rowAnchor(for: PanelRowID.groups)
            )
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "square.stack.3d.up")
                Text("Proxy Groups", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                Spacer(minLength: Metrics.columnSpacing)
                if model.isCoreRunning {
                    groupCountLabel(groupCount)
                        .font(Typography.detail)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen, isFocused: isFocused))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(PanelRowID.groups, topOffset: minY)
        }
        .disabled(!model.isCoreRunning)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(accessibilityValue(isOpen: isOpen, count: groupCount))
        .accessibilityHint(Text("Opens proxy groups", bundle: .module))
        .help(Text("Show proxy groups and pick nodes", bundle: .module))
    }

    @ViewBuilder
    private func groupCountLabel(_ count: Int) -> some View {
        if count == 1 {
            Text("1 group", bundle: .module)
        } else {
            Text("\(count) groups", bundle: .module)
        }
    }

    private func accessibilityValue(isOpen: Bool, count: Int) -> Text {
        guard model.isCoreRunning else {
            return Text("Unavailable", bundle: .module)
        }
        let summary =
            count == 1
            ? Text("1 group", bundle: .module)
            : Text("\(count) groups", bundle: .module)
        if isOpen {
            return summary + Text(verbatim: ", ") + Text("Expanded", bundle: .module)
        }
        return summary
    }
}
