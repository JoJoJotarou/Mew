import SwiftUI

/// The part of the panel between the switches and the bottom menu: menu rows like the
/// bottom menu's. 订阅 in every mode; then 规则's 代理组 or 全局's 节点, each opening a
/// flyout; 直连 has nothing to pick. Nothing in it scrolls or unfolds.
struct PanelMiddle: View {
    let model: MenuBarModel
    let scroll: MiddleScrollState

    static let verticalPadding = BottomMenu.verticalPadding

    var body: some View {
        VStack(spacing: 0) {
            SubscriptionMenuRow(model: model, scroll: scroll)
            switch model.mode {
            case .rule:
                ProxyGroupsRow(model: model, scroll: scroll)
                    .transition(.opacity)
            case .global:
                GlobalNodeRow(model: model, scroll: scroll)
                    .transition(.opacity)
            case .direct:
                EmptyView()
            }
        }
        .padding(.vertical, Self.verticalPadding)
        .coordinateSpace(.named(MiddleScrollState.rowSpace))
        // Where the middle starts in the panel: changes with layout only.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { top in
            scroll.top = top
        }
    }
}

/// Where the middle's rows sit, for lining a flyout up with the row that opened it. Read
/// only on a click, so nothing observes it.
final class MiddleScrollState {
    nonisolated static let rowSpace = "middleRows"

    /// The middle's top in the panel.
    var top: CGFloat = 0
    /// The top of each row that opens a flyout, in the middle.
    var rowTops: [MenuBarModel.Detail: CGFloat] = [:]

    /// Where the row that opens `detail` starts now, from the panel's top.
    func anchor(for detail: MenuBarModel.Detail) -> CGFloat {
        top + (rowTops[detail] ?? 0)
    }
}

extension View {
    /// Records where this row sits in the middle, for `MiddleScrollState.anchor`.
    func reportsRowTop(_ detail: MenuBarModel.Detail, to scroll: MiddleScrollState) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MiddleScrollState.rowSpace)).minY
        } action: { minY in
            scroll.rowTops[detail] = minY
        }
    }
}
