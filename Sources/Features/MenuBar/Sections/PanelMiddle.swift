import AppKitBridge
import SwiftUI

/// The one part of the panel that grows, between the switches and the bottom menu: menu
/// rows like the bottom menu's. 订阅 in every mode; then 规则's 代理组, which unfolds its
/// groups under itself, or 全局's 节点; 直连 has nothing to pick.
///
/// Its rows stay put. Only 规则's unfolded group list scrolls, between a hairline under
/// 代理组 and the one above the bottom menu; in 全局 and 直连 nothing scrolls.
///
/// Its layout is deterministic: eager `VStack`s, so the content's height never depends on
/// which rows happen to be on screen. Scrolling writes a single number,
/// `MiddleScrollState.offset`, which nothing observes.
struct PanelMiddle: View {
    @Bindable var model: MenuBarModel
    let scroll: MiddleScrollState
    /// Where the group list's scroll starts, for renders of a scrolled panel; nil in the app.
    let scrollAnchor: UnitPoint?

    static let verticalPadding = BottomMenu.verticalPadding

    var body: some View {
        let showsGroupList = model.mode == .rule && model.isGroupsExpanded
        VStack(spacing: 0) {
            SubscriptionMenuRow(model: model, scroll: scroll)
            switch model.mode {
            case .rule:
                ProxyGroupsRow(model: model)
                    .transition(.opacity)
            case .global:
                GlobalNodeRow(model: model, scroll: scroll)
                    .transition(.opacity)
            case .direct:
                EmptyView()
            }
            if showsGroupList {
                groupList
                    .transition(.opacity)
            }
        }
        .padding(.top, Self.verticalPadding)
        // The group list runs to the hairline above the bottom menu and keeps this padding
        // inside its scrolled content.
        .padding(.bottom, showsGroupList ? 0 : Self.verticalPadding)
        .coordinateSpace(.named(MiddleScrollState.rowSpace))
        // Where the middle starts in the panel: changes with layout, never with scrolling.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { top in
            scroll.top = top
        }
    }

    private var groupList: some View {
        ScrollView {
            ProxyGroupList(model: model, scroll: scroll)
                .padding(.bottom, Self.verticalPadding)
                .coordinateSpace(.named(MiddleScrollState.listSpace))
                .onGeometryChange(for: CGFloat.self) { proxy in
                    -proxy.frame(in: .named(MiddleScrollState.viewportSpace)).minY
                } action: { offset in
                    scroll.offset = offset
                }
                .scrollBarWithoutTrack()
        }
        .coordinateSpace(.named(MiddleScrollState.viewportSpace))
        .defaultScrollAnchor(scrollAnchor)
        // Drawn over the list's top edge, so it takes no height: unfolding adds exactly
        // the groups' rows.
        .overlay(alignment: .top) { Hairline() }
        // Where the list starts in the middle: changes with layout, never with scrolling.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MiddleScrollState.rowSpace)).minY
        } action: { top in
            scroll.listTop = top
        }
    }
}

/// Where the middle's rows sit, for lining a flyout up with the row that opened it. Read
/// only on a click, so nothing observes it.
final class MiddleScrollState {
    nonisolated static let rowSpace = "middleRows"
    nonisolated static let viewportSpace = "middleViewport"
    nonisolated static let listSpace = "middleList"

    /// How far the group list has scrolled.
    var offset: CGFloat = 0
    /// The middle's top in the panel.
    var top: CGFloat = 0
    /// The group list's top in the middle.
    var listTop: CGFloat = 0
    /// The top of each fixed row that opens a flyout, in the middle.
    var rowTops: [MenuBarModel.Detail: CGFloat] = [:]
    /// The top of each group row, in the group list's scrolled content.
    var listRowTops: [MenuBarModel.Detail: CGFloat] = [:]

    /// Where the row that opens `detail` starts now, from the panel's top.
    func anchor(for detail: MenuBarModel.Detail) -> CGFloat {
        if let listRowTop = listRowTops[detail] {
            return top + listTop + listRowTop - offset
        }
        return top + (rowTops[detail] ?? 0)
    }
}

extension View {
    /// Records where this fixed row sits in the middle, for `MiddleScrollState.anchor`.
    func reportsRowTop(_ detail: MenuBarModel.Detail, to scroll: MiddleScrollState) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MiddleScrollState.rowSpace)).minY
        } action: { minY in
            scroll.rowTops[detail] = minY
        }
    }

    /// Records where this group row sits in the group list's scrolled content.
    func reportsListRowTop(_ detail: MenuBarModel.Detail, to scroll: MiddleScrollState) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(MiddleScrollState.listSpace)).minY
        } action: { minY in
            scroll.listRowTops[detail] = minY
        }
    }
}
