import AppKitBridge
import SwiftUI

/// A flyout's list. Like a macOS submenu its first item sits level with the row that
/// opened it, `firstRowTop` below the flyout's top. The groups' flyout lists the groups.
/// A node list (a group's nodes, pushed in its place, or 全局's)
/// starts with its navigation bar (`NodeListHeader`) and a full-width search field (left
/// out below `MenuBarModel.searchHiddenBelow` members, the bar then saying the count);
/// 全局's has one row, the search field beside the sort and test buttons, and no count. An
/// inset divider follows and the rows: the policies, an inset hairline on the boundary between
/// rows, the nodes. It has no footer. The subscription flyout lists the subscriptions, then its actions under an
/// inset divider; a submenu lists its actions. The scrolling part runs edge to edge
/// between those dividers (or the flyout's own edges), so scrolled rows are cut off
/// cleanly there; nothing fades.
///
/// Every height in it is fixed, so `height(of:in:)` knows the whole list's height before
/// anything is laid out, and the flyout's window can be sized before it shows.
struct DetailList: View {
    @Bindable var model: MenuBarModel
    let detail: MenuBarModel.Detail
    let maxHeight: CGFloat
    var hoveredEntryID: String?
    /// Closes the panel, for an action that hands over to another app.
    let dismiss: () -> Void
    /// Closes the panel and opens Settings.
    let openSettings: () -> Void

    private struct ScrollTrigger: Equatable {
        let detail: MenuBarModel.Detail
        let isSearching: Bool
    }

    static let topPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 8
    /// Where the first item starts, from the list's top: the flyout lines it up with the
    /// row that opened it.
    static let firstRowTop = topPadding
    /// Places the selected row at 30% from the top of the visible list when it opens.
    static let selectionTopFraction: CGFloat = 0.30
    static let dividerSpacing = BottomMenu.dividerSpacing
    /// A divider between a submenu's groups, with its room above and below.
    static let sectionDividerHeight = 1 + 2 * dividerSpacing
    /// Between a group's navigation bar and its search field.
    static let headerSpacing: CGFloat = 2

    var body: some View {
        let isSearching = !model.memberQuery.trimmingCharacters(in: .whitespaces).isEmpty
        let names = detail.listsNodes ? model.listedMembers(of: detail) : []
        let dividerAt = detail.listsNodes ? Self.dividerAt(in: names, model: model) : nil
        let layout = Layout(of: detail, in: model)
        let height = layout.height(itemCount: Self.shownItemCount(of: detail, in: model), cappedAt: maxHeight)
        let viewport = height - layout.head - layout.tail
        let selected = isSearching ? nil : selectedIndex(names: names)
        VStack(spacing: 0) {
            if detail.listsNodes {
                let showsSearch = detail != .global && model.showsSearch(in: detail)
                NodeListHeader(
                    model: model, detail: detail, canTestAll: model.listedNodeCount(of: detail) > 0,
                    memberCount: Self.navigationBarCount(of: detail, in: model)
                )
                .padding(.top, Self.topPadding)
                .padding(.bottom, showsSearch ? Self.headerSpacing : Self.dividerSpacing)
                if showsSearch {
                    MemberSearchField(query: $model.memberQuery, memberCount: model.memberCounts(of: detail).members)
                        .padding(.horizontal, PanelMetrics.gutter)
                        .padding(.bottom, Self.dividerSpacing)
                }
                Hairline()
            }
            ScrollView {
                rows(names: names, dividerAt: dividerAt, viewport: viewport, layout: layout, selectedIndex: selected)
                    .padding(.top, layout.contentTop)
                    .padding(.bottom, layout.contentBottom)
                    .scrollBarWithoutTrack()
                    .initialScrollOffset(trigger: ScrollTrigger(detail: detail, isSearching: isSearching)) {
                        viewportHeight, documentHeight in
                        Self.initialOffset(
                            selectedIndex: selected, itemHeight: layout.itemHeight, viewport: viewportHeight,
                            document: documentHeight)
                    }
            }
            if detail == .subscriptions {
                Hairline()
                VStack(spacing: 0) {
                    actions(PanelAction.subscriptionActions)
                }
                .padding(.top, Self.dividerSpacing)
                .padding(.bottom, Self.bottomPadding)
            }
        }
        .frame(height: height)
    }

    /// The member count a group's navigation bar says: only when no search field says it,
    /// so the count shows once. 全局's header has no title to say it in.
    static func navigationBarCount(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int? {
        guard case .group = detail, !model.showsSearch(in: detail) else { return nil }
        return model.memberCounts(of: detail).members
    }

    /// The selected row's index in the unfiltered list, if it shows.
    private func selectedIndex(names: [String]) -> Int? {
        switch detail {
        case .group(let name):
            guard let selected = model.group(named: name)?.selected else { return nil }
            return names.firstIndex(of: selected)
        case .global:
            return names.firstIndex(of: model.globalSelection)
        case .subscriptions:
            return model.subscriptions.firstIndex { $0.id == model.currentSubscriptionID }
        case .groups, .menu:
            return nil
        }
    }

    /// Where the list opens: the selected row 30% down the visible list, clamped to what
    /// scrolls; the top when nothing is selected.
    static func initialOffset(selectedIndex: Int?, itemHeight: CGFloat, viewport: CGFloat, document: CGFloat)
        -> CGFloat
    {
        guard let selectedIndex else { return 0 }
        let wanted = CGFloat(selectedIndex) * itemHeight - viewport * selectionTopFraction
        // On a row boundary: a capped list is a whole number of rows tall, so its last
        // visible row then ends at the divider instead of being cut.
        let onRowBoundary = (wanted / itemHeight).rounded() * itemHeight
        return min(max(onRowBoundary, 0), max(document - viewport, 0))
    }

    /// The list's height with nothing filtered; past the cap its items scroll.
    static func height(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> CGFloat {
        Layout(of: detail, in: model).height(itemCount: itemCount(of: detail, in: model))
    }

    /// A flyout's height on this screen: its list's own, or less than the cap, shrunk to
    /// whole rows so the rows at rest are never cut by the bottom divider. The first row
    /// keeps its place under the flyout's top either way.
    static func height(of detail: MenuBarModel.Detail, in model: MenuBarModel, cappedAt cap: CGFloat) -> CGFloat {
        Layout(of: detail, in: model).height(itemCount: itemCount(of: detail, in: model), cappedAt: cap)
    }

    /// The height the list takes now: `height(of:in:cappedAt:)`, less what a search
    /// filters out.
    static func shownHeight(of detail: MenuBarModel.Detail, in model: MenuBarModel, cappedAt cap: CGFloat)
        -> CGFloat
    {
        Layout(of: detail, in: model).height(itemCount: shownItemCount(of: detail, in: model), cappedAt: cap)
    }

    /// Where the shown node list's divider sits: on top of its first node, when policies
    /// come before it; nil when either part is empty, or for any other list.
    static func dividerAt(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int? {
        guard detail.listsNodes else { return nil }
        return dividerAt(in: model.listedMembers(of: detail), model: model)
    }

    private static func dividerAt(in names: [String], model: MenuBarModel) -> Int? {
        let policies = model.policyCount(in: names)
        return policies > 0 && policies < names.count ? policies : nil
    }

    /// The items the list shows with nothing filtered.
    private static func itemCount(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int {
        switch detail {
        case .group, .global: model.memberCounts(of: detail).members
        case .groups: model.groups.count
        case .subscriptions: model.subscriptions.count
        case .menu(let submenu): submenu.actions(in: model).count
        }
    }

    /// The items the list shows now: a node list's, less what a search filters out.
    private static func shownItemCount(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int {
        detail.listsNodes ? model.listedMembers(of: detail).count : itemCount(of: detail, in: model)
    }

    /// The fixed heights around a flyout's scrolling part.
    private struct Layout {
        /// Above the scrolling part: a group's navigation bar, search field (when it
        /// shows) and divider; 全局's one row (search field and buttons) and divider; or nothing.
        let head: CGFloat
        /// Below it: the subscription flyout's actions under their divider, or nothing.
        let tail: CGFloat
        let itemHeight: CGFloat
        /// Between the items: a submenu's dividers between its groups of actions. A node
        /// list's divider between its policies and its nodes takes no room (`NodeRows`).
        var dividers: CGFloat = 0

        init(of detail: MenuBarModel.Detail, in model: MenuBarModel) {
            switch detail {
            case .group, .global:
                head =
                    DetailList.topPadding + NodeListHeader.height
                    + (detail != .global && model.showsSearch(in: detail)
                        ? DetailList.headerSpacing + MemberSearchField.height : 0)
                    + DetailList.dividerSpacing + 1
                tail = 0
                itemHeight = NodeRows.rowHeight
            case .groups:
                head = 0
                tail = 0
                itemHeight = PanelMetrics.rowHeight
            case .subscriptions:
                head = 0
                tail =
                    1 + DetailList.dividerSpacing
                    + CGFloat(PanelAction.subscriptionActions.count) * PanelMetrics.rowHeight
                    + DetailList.bottomPadding
                itemHeight = PanelMetrics.twoLineRowHeight
            case .menu(let submenu):
                head = 0
                tail = 0
                itemHeight = PanelMetrics.rowHeight
                dividers = CGFloat(submenu.sections(in: model).count - 1) * DetailList.sectionDividerHeight
            }
        }

        /// Inside the scrolling part, above the first item: room under the divider, or the
        /// flyout's top padding.
        var contentTop: CGFloat { head > 0 ? DetailList.dividerSpacing : DetailList.topPadding }
        var contentBottom: CGFloat { tail > 0 ? DetailList.dividerSpacing : DetailList.bottomPadding }

        func height(itemCount: Int) -> CGFloat {
            head + contentTop + itemsHeight(itemCount) + dividers + contentBottom + tail
        }

        /// The first `count` items' height.
        private func itemsHeight(_ count: Int) -> CGFloat {
            // An empty list still shows one row: "No matching nodes".
            return CGFloat(max(count, 1)) * itemHeight
        }

        /// The height on a screen: the whole list, or the cap with the scrolling part cut
        /// back to whole rows, so a row is never sliced through at rest. The room under the
        /// divider (or the flyout's top padding) stays in front of the rows, where it is at
        /// rest, so only whole rows fit after it.
        func height(itemCount: Int, cappedAt cap: CGFloat) -> CGFloat {
            let full = height(itemCount: itemCount)
            guard full > cap else { return full }
            let room = cap - head - tail - dividers - contentTop
            let rows = max(1, (room / itemHeight).rounded(.down))
            return head + contentTop + rows * itemHeight + dividers + tail
        }
    }

    @ViewBuilder private func rows(
        names: [String], dividerAt: Int?, viewport: CGFloat, layout: Layout, selectedIndex: Int?
    ) -> some View {
        switch detail {
        case .group, .global:
            if names.isEmpty {
                NoMatchingNodes()
            } else {
                let document = layout.contentTop + CGFloat(names.count) * layout.itemHeight + layout.contentBottom
                NodeRows(
                    model: model, detail: detail, names: names, dividerAt: dividerAt, hoveredEntryID: hoveredEntryID,
                    viewportHeight: viewport, topInset: layout.contentTop,
                    initialOffset: Self.initialOffset(
                        selectedIndex: selectedIndex, itemHeight: layout.itemHeight, viewport: viewport,
                        document: document))
            }
        case .groups:
            ProxyGroupList(model: model)
        case .subscriptions:
            SubscriptionRows(model: model, hoveredEntryID: hoveredEntryID)
        case .menu(let submenu):
            VStack(spacing: 0) {
                ForEach(Array(submenu.sections(in: model).enumerated()), id: \.offset) { index, section in
                    if index > 0 {
                        Hairline()
                            .padding(.vertical, Self.dividerSpacing)
                    }
                    actions(section)
                }
            }
        }
    }

    private func actions(_ actions: [PanelAction]) -> some View {
        let placement: ActionRow.IconPlacement = detail == .subscriptions ? .subscriptionRail : .flyoutGutter
        return ForEach(actions, id: \.self) { action in
            ActionRow(
                model: model, action: action, dismiss: dismiss, openSettings: openSettings, iconPlacement: placement)
        }
    }
}
