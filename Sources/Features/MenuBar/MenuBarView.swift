import AppKit
import DesignSystem
import Profiles
import Runtime
import SwiftUI

/// The main menu bar panel shell: compact live status header, flyout-opening rows
/// (`Subscriptions`, `Proxy Groups`, `Core`), divider, and `Settings…` / `Quit Mew`.
///
/// The panel takes its own height up to `maxHeight` and pins itself to the top of its
/// transparent window so height changes never move the window frame.
public struct MenuBarView: View {
    private let model: MenuBarModel
    private let maxHeight: CGFloat
    private let panelHeightChanged: (CGFloat) -> Void

    public init(
        model: MenuBarModel,
        maxHeight: CGFloat = 664,
        panelHeightChanged: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.model = model
        self.maxHeight = maxHeight
        self.panelHeightChanged = panelHeightChanged
    }

    public var body: some View {
        panelContent
            .frame(width: Metrics.panelWidth)
            .frame(maxHeight: maxHeight)
            .coordinateSpace(.named(PanelSurface.coordinateSpace))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                panelHeightChanged(height)
            }
            .panelChrome()
            .padding(PanelMetrics.shadowEdgeInsets)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private var panelContent: some View {
        VStack(spacing: 0) {
            HeroView(model: model)
            Hairline()
            ControlsSection(model: model)
            Hairline()
            navigationSection
            Hairline()
            bottomSection
        }
    }

    private var navigationSection: some View {
        VStack(spacing: 0) {
            SubscriptionRow(model: model)
            switch model.outboundMode {
            case .rule:
                ProxyGroupsRow(model: model)
            case .global:
                GlobalNodeRow(model: model)
            case .direct:
                EmptyView()
            }
            flyoutRow(
                id: PanelRowID.core,
                flyout: .core,
                icon: "cpu",
                title: Text("Core", bundle: .module)
            )
        }
        .padding(.vertical, Metrics.sectionSpacing)
    }

    private var bottomSection: some View {
        VStack(spacing: 0) {
            shortcutRow(
                id: PanelRowID.settings,
                icon: "gearshape",
                title: Text("Settings…", bundle: .module),
                shortcut: .settings,
                action: { model.requestOpenSettings() }
            )
            shortcutRow(
                id: PanelRowID.quit,
                icon: "power",
                title: Text("Quit Mew", bundle: .module),
                shortcut: .quit,
                action: { model.requestQuit() }
            )
        }
        .padding(.vertical, Metrics.sectionSpacing)
    }

    private func flyoutRow(
        id: String,
        flyout: Flyout,
        icon: String,
        title: Text
    ) -> some View {
        let isOpen = model.activeFlyout?.kind == flyout.kind
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == id
        return Button {
            model.toggleFlyout(flyout, anchorOffset: model.rowAnchor(for: id))
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: icon)
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                Spacer(minLength: Metrics.columnSpacing)
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen, isFocused: isFocused))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(id, topOffset: minY)
        }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(isOpen ? Text("Expanded", bundle: .module) : Text(verbatim: ""))
    }

    private func shortcutRow(
        id: String,
        icon: String,
        title: Text,
        shortcut: PanelShortcut,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == id
        return Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: icon)
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                Spacer(minLength: Metrics.columnSpacing)
                Text(verbatim: shortcut.label)
                    .font(Typography.row)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
    }
}

#if DEBUG
    #Preview {
        MenuBarView(model: MenuBarModel())
    }
#endif
