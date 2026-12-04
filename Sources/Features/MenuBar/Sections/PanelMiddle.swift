import AppKitBridge
import SwiftUI

/// The one part of the panel that grows or scrolls, between the switches and the bottom
/// menu: menu rows like the bottom menu's. 订阅 in every mode; then 规则's 代理组, which
/// unfolds its groups in place, or 全局's 节点; 直连 has nothing to pick.
///
/// Its layout is deterministic: an eager `VStack`, so the content's height never depends
/// on which rows happen to be on screen. Scrolling writes a single number,
/// `MiddleScrollState.offset`, which nothing observes.
struct PanelMiddle: View {
    @Bindable var model: MenuBarModel
    let scroll: MiddleScrollState
    /// Where the scroll starts, for renders of a scrolled panel; nil in the app.
    let scrollAnchor: UnitPoint?

    static let verticalPadding = BottomMenu.verticalPadding

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SubscriptionMenuRow(model: model, scroll: scroll)
                switch model.mode {
                case .rule:
                    ProxyGroupsSection(model: model, scroll: scroll)
                        .transition(.opacity)
                case .global:
                    GlobalNodeRow(model: model, scroll: scroll)
                        .transition(.opacity)
                case .direct:
                    EmptyView()
                }
            }
            .padding(.vertical, Self.verticalPadding)
            .coordinateSpace(.named(MiddleScrollState.contentSpace))
            .onGeometryChange(for: CGFloat.self) { proxy in
                -proxy.frame(in: .named(MiddleScrollState.viewportSpace)).minY
            } action: { offset in
                scroll.offset = offset
            }
            .scrollBarWithoutTrack()
        }
        .coordinateSpace(.named(MiddleScrollState.viewportSpace))
        .defaultScrollAnchor(scrollAnchor)
        // Where the middle starts in the panel: changes with layout, never with scrolling.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { top in
            scroll.top = top
        }
        .mask(EdgeFade(length: 6))
    }
}

/// Where the middle's rows sit, for lining a flyout up with the row that opened it. Read
/// only on a click, so nothing observes it.
final class MiddleScrollState {
    nonisolated static let viewportSpace = "middleViewport"
    nonisolated static let contentSpace = "middleContent"

    /// How far the content has scrolled.
    var offset: CGFloat = 0
    /// The middle's top in the panel.
    var top: CGFloat = 0
    /// The top of each row that opens a flyout, in the content.
    var rowTops: [MenuBarModel.Detail: CGFloat] = [:]

    /// Where the row that opens `detail` starts now, from the panel's top.
    func anchor(for detail: MenuBarModel.Detail) -> CGFloat {
        top + (rowTops[detail] ?? 0) - offset
    }
}

extension View {
    /// Records where this row sits in the middle's content, for `MiddleScrollState.anchor`.
    func reportsRowTop(_ detail: MenuBarModel.Detail, to scroll: MiddleScrollState) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MiddleScrollState.contentSpace)).minY
        } action: { minY in
            scroll.rowTops[detail] = minY
        }
    }
}
