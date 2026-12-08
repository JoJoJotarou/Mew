import AppKit
import DesignSystem
import Profiles
import Runtime
import SwiftUI

/// The main menu bar panel shell: compact live status header, flyout-opening rows
/// (`Subscriptions`, `Proxy Groups`), divider, and the fixed-height `BottomMenuSection`.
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
            BottomMenuSection(model: model)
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
        }
        .padding(.vertical, Metrics.sectionSpacing)
    }
}

#if DEBUG
    #Preview {
        MenuBarView(model: MenuBarModel())
    }
#endif
