import AppKitBridge
import SwiftUI

/// A flyout's list. Like a macOS submenu it has no header: its first item sits level with
/// the row that opened it, `firstRowTop` below the flyout's top. A node flyout starts with
/// its search row, then the nodes, then a footer pinned under an inset divider; the
/// subscription flyout lists the subscriptions, then its actions under an inset divider; a
/// submenu lists its actions. Every height in it is
/// fixed, so `height(of:in:)` knows the whole list's height before anything is laid out,
/// and the flyout's window can be sized before it shows.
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

    private enum ResolvedRows {
        case group(ProxyGroup, [String])
        case global([String])
        case subscriptions([Subscription])
        case menu([PanelAction])
        case empty

        var count: Int {
            switch self {
            case .group(_, let names), .global(let names): names.count
            case .subscriptions(let subscriptions): subscriptions.count
            case .menu(let actions): actions.count
            case .empty: 0
            }
        }
    }

    static let topPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 8
    /// Where the first item starts, from the list's top: the flyout lines it up with the
    /// row that opened it.
    static let firstRowTop = topPadding
    /// Places the selected row at 30% from the top of the visible list when it opens.
    static let selectionTopFraction: CGFloat = 0.30
    static let dividerSpacing = BottomMenu.dividerSpacing

    var body: some View {
        let isSearching = !model.memberQuery.trimmingCharacters(in: .whitespaces).isEmpty
        let resolved = resolveRows()
        let footer = model.footer(for: detail)
        let selectedIndex = isSearching ? nil : self.selectedIndex(in: resolved)
        let itemHeight = Self.itemHeight(of: detail)
        let totalHeight = Self.height(of: detail, itemCount: resolved.count, hasFooter: footer != nil)
        VStack(spacing: 0) {
            if detail.listsNodes {
                NodeToolbar(model: model, detail: detail)
                    .padding(.bottom, MemberSearchField.bottomSpacing)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    rows(resolved)
                }
                .scrollBarWithoutTrack()
                .initialScrollOffset(trigger: ScrollTrigger(detail: detail, isSearching: isSearching)) {
                    viewportHeight, _ in
                    guard !isSearching, let selectedIndex else { return 0 }
                    return CGFloat(selectedIndex) * itemHeight - viewportHeight * Self.selectionTopFraction
                }
            }
            .mask(EdgeFade(length: 6))
            if let footer {
                Hairline()
                    .padding(.vertical, Self.dividerSpacing)
                NodeFooterView(footer: footer)
            }
            if detail == .subscriptions {
                Hairline()
                    .padding(.vertical, Self.dividerSpacing)
                VStack(spacing: 0) {
                    actions(PanelAction.subscriptionActions)
                }
            }
        }
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
        .frame(height: min(totalHeight, maxHeight))
    }

    private func resolveRows() -> ResolvedRows {
        switch detail {
        case .group(let name):
            guard let group = model.group(named: name) else { return .empty }
            return .group(group, model.selectableMembers(of: group, matching: model.memberQuery))
        case .global:
            return .global(model.globalMembers(matching: model.memberQuery))
        case .subscriptions:
            return .subscriptions(model.subscriptions)
        case .menu(let submenu):
            return .menu(submenu.actions)
        }
    }

    private func selectedIndex(in resolved: ResolvedRows) -> Int? {
        switch resolved {
        case .group(let group, let names):
            guard let selected = group.selected else { return nil }
            return names.firstIndex(of: selected)
        case .global(let names):
            return names.firstIndex(of: model.globalSelection)
        case .subscriptions(let subscriptions):
            return subscriptions.firstIndex { $0.id == model.currentSubscriptionID }
        case .menu, .empty:
            return nil
        }
    }

    /// The height of each item in the scrolling part.
    private static func itemHeight(of detail: MenuBarModel.Detail) -> CGFloat {
        switch detail {
        case .group, .global, .subscriptions: PanelMetrics.twoLineRowHeight
        case .menu: PanelMetrics.rowHeight
        }
    }

    /// The list's height with nothing filtered; past the cap its items scroll.
    static func height(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> CGFloat {
        let items: Int
        switch detail {
        case .group(let name):
            items = model.group(named: name).map { model.selectableMembers(of: $0).count } ?? 0
        case .global:
            items = model.globalMembers().count
        case .subscriptions:
            items = model.subscriptions.count
        case .menu(let submenu):
            items = submenu.actions.count
        }
        return height(of: detail, itemCount: items, hasFooter: model.footer(for: detail) != nil)
    }

    private static func height(of detail: MenuBarModel.Detail, itemCount: Int, hasFooter: Bool) -> CGFloat {
        var chrome = topPadding + bottomPadding
        switch detail {
        case .group, .global:
            chrome += MemberSearchField.height + MemberSearchField.bottomSpacing
            if hasFooter {
                chrome += 1 + 2 * dividerSpacing + NodeFooterView.height
            }
        case .subscriptions:
            chrome += 1 + 2 * dividerSpacing + CGFloat(PanelAction.subscriptionActions.count) * PanelMetrics.rowHeight
        case .menu:
            break
        }
        // An empty list still shows one row: "No matching nodes".
        return chrome + CGFloat(max(itemCount, 1)) * itemHeight(of: detail)
    }

    @ViewBuilder private func rows(_ resolved: ResolvedRows) -> some View {
        switch resolved {
        case .group(let group, let names):
            MemberList(model: model, group: group, names: names, hoveredEntryID: hoveredEntryID)
        case .global(let names):
            GlobalMemberList(model: model, names: names, hoveredEntryID: hoveredEntryID)
        case .subscriptions(let subscriptions):
            ForEach(subscriptions) { subscription in
                SubscriptionEntry(
                    model: model,
                    subscription: subscription,
                    isHoveredOverride: hoveredEntryID == subscription.id
                )
            }
        case .menu(let submenuActions):
            actions(submenuActions)
        case .empty:
            EmptyView()
        }
    }

    private func actions(_ actions: [PanelAction]) -> some View {
        ForEach(actions, id: \.self) { action in
            ActionRow(model: model, action: action, dismiss: dismiss, openSettings: openSettings)
        }
    }
}
