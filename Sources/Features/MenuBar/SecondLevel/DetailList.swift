import AppKitBridge
import SwiftUI

/// A flyout's list. Like a macOS submenu it has no header: its first item sits level with
/// the row that opened it, `firstRowTop` below the flyout's top. A node flyout starts with
/// its toolbar (the search field and two buttons), then an inset divider, the nodes, and a
/// footer under another inset divider; the subscription flyout lists the subscriptions,
/// then its actions under an inset divider; a submenu lists its actions. The scrolling
/// part runs edge to edge between those dividers (or the flyout's own edges), so scrolled
/// rows are cut off cleanly there; nothing fades.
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

    var body: some View {
        let isSearching = !model.memberQuery.trimmingCharacters(in: .whitespaces).isEmpty
        let names = detail.listsNodes ? model.listedMembers(of: detail) : []
        let footer = model.footer(for: detail)
        let layout = Layout(of: detail, in: model)
        let itemCount = detail.listsNodes ? names.count : Self.itemCount(of: detail, in: model)
        let height = layout.height(itemCount: itemCount, cappedAt: maxHeight)
        let viewport = height - layout.head - layout.tail
        let selected = isSearching ? nil : selectedIndex(names: names)
        VStack(spacing: 0) {
            if detail.listsNodes {
                NodeToolbar(model: model, detail: detail, canTestAll: model.listedNodeCount(of: detail) > 0)
                    .padding(.top, Self.topPadding)
                    .padding(.bottom, Self.dividerSpacing)
                Hairline()
            }
            ScrollView {
                rows(names: names, viewport: viewport, layout: layout, selectedIndex: selected)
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
            if let footer {
                Hairline()
                NodeFooterView(footer: footer)
                    .padding(.top, Self.dividerSpacing)
                    .padding(.bottom, Self.bottomPadding)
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
        case .menu:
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
        Layout(of: detail, in: model).height(itemCount: rowCount(of: detail, in: model))
    }

    /// A flyout's height on this screen: its list's own, or less than the cap, shrunk to
    /// whole rows so the rows at rest are never cut by the footer's divider. The first row
    /// keeps its place under the flyout's top either way.
    static func height(of detail: MenuBarModel.Detail, in model: MenuBarModel, cappedAt cap: CGFloat) -> CGFloat {
        Layout(of: detail, in: model).height(itemCount: rowCount(of: detail, in: model), cappedAt: cap)
    }

    /// The rows the list shows with nothing filtered.
    private static func rowCount(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int {
        switch detail {
        case .group(let name):
            model.group(named: name).map { model.selectableMembers(of: $0).count } ?? 0
        case .global:
            model.globalMembers().count
        case .subscriptions, .menu:
            itemCount(of: detail, in: model)
        }
    }

    private static func itemCount(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> Int {
        switch detail {
        case .group, .global: 0
        case .subscriptions: model.subscriptions.count
        case .menu(let submenu): submenu.actions(in: model).count
        }
    }

    /// The fixed heights around a flyout's scrolling part.
    private struct Layout {
        /// Above the scrolling part: the toolbar and its divider, or nothing.
        let head: CGFloat
        /// Below it: the footer or the actions under their divider, or nothing.
        let tail: CGFloat
        let itemHeight: CGFloat
        /// Between the items: a submenu's dividers between its groups of actions.
        var dividers: CGFloat = 0

        init(of detail: MenuBarModel.Detail, in model: MenuBarModel) {
            let hasFooter = model.footer(for: detail) != nil
            switch detail {
            case .group, .global:
                head = DetailList.topPadding + MemberSearchField.height + DetailList.dividerSpacing + 1
                tail = hasFooter ? 1 + DetailList.dividerSpacing + NodeFooterView.height + DetailList.bottomPadding : 0
                itemHeight = PanelMetrics.twoLineRowHeight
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
            // An empty list still shows one row: "No matching nodes".
            head + contentTop + CGFloat(max(itemCount, 1)) * itemHeight + dividers + contentBottom + tail
        }

        /// The height on a screen: the whole list, or the cap with the scrolling part cut
        /// back to whole rows, so a row is never sliced through at rest. The room under the
        /// divider (or the flyout's top padding) stays in front of the rows, where it is at
        /// rest, so only whole rows fit after it.
        func height(itemCount: Int, cappedAt cap: CGFloat) -> CGFloat {
            let full = height(itemCount: itemCount)
            guard full > cap else { return full }
            let rows = max(1, ((cap - head - tail - dividers - contentTop) / itemHeight).rounded(.down))
            return head + contentTop + rows * itemHeight + dividers + tail
        }
    }

    @ViewBuilder private func rows(names: [String], viewport: CGFloat, layout: Layout, selectedIndex: Int?)
        -> some View
    {
        switch detail {
        case .group, .global:
            if names.isEmpty {
                NoMatchingNodes()
            } else {
                let document = layout.contentTop + CGFloat(names.count) * layout.itemHeight + layout.contentBottom
                NodeRows(
                    model: model, detail: detail, names: names, hoveredEntryID: hoveredEntryID,
                    viewportHeight: viewport, topInset: layout.contentTop,
                    initialOffset: Self.initialOffset(
                        selectedIndex: selectedIndex, itemHeight: layout.itemHeight, viewport: viewport,
                        document: document))
            }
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
        ForEach(actions, id: \.self) { action in
            ActionRow(
                model: model, action: action, dismiss: dismiss, openSettings: openSettings, alignsIconToGutter: true)
        }
    }
}
