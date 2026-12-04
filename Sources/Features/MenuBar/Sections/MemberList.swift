import AppKitBridge
import SwiftUI

/// A node flyout's rows: a group's members or 全局's proxies, as `DetailList` lists them.
///
/// Only the rows on screen exist, plus a few either side: every row is the same height,
/// so empty room stands in for the rest and the list's height never changes. The clip
/// view's offset moves that window one row at a time, so opening at the selected row
/// deep in a long list builds only the rows around it.
///
/// It reads the model once and hands each row plain values; a row compares equal when
/// they are unchanged, so a landing delay, a new pick or a moved hover redraws only the
/// rows it touches.
struct NodeRows: View {
    let model: MenuBarModel
    let detail: MenuBarModel.Detail
    let names: [String]
    var hoveredEntryID: String?
    /// The scrolling part's height: how many rows show at once.
    let viewportHeight: CGFloat
    /// Room above the first row inside the scrolled content.
    let topInset: CGFloat
    /// The first row on screen; moves with the clip view.
    @State private var firstVisibleRow: Int

    /// Rows kept beyond each end of the visible ones, so a fast scroll never shows a gap
    /// before the window catches up.
    static let bufferRows = 3
    static let rowHeight = PanelMetrics.twoLineRowHeight

    /// `initialOffset` is where the list opens (`DetailList.initialOffset`).
    init(
        model: MenuBarModel, detail: MenuBarModel.Detail, names: [String], hoveredEntryID: String?,
        viewportHeight: CGFloat, topInset: CGFloat, initialOffset: CGFloat
    ) {
        self.model = model
        self.detail = detail
        self.names = names
        self.hoveredEntryID = hoveredEntryID
        self.viewportHeight = viewportHeight
        self.topInset = topInset
        _firstVisibleRow = State(initialValue: Self.firstVisibleRow(at: initialOffset, topInset: topInset))
    }

    var body: some View {
        let shown = Self.window(firstVisibleRow: firstVisibleRow, count: names.count, viewport: viewportHeight)
        let group: ProxyGroup? = if case .group(let name) = detail { model.group(named: name) } else { nil }
        let actions = actions(groupName: group?.name)
        VStack(spacing: 0) {
            Color.clear.frame(height: CGFloat(shown.lowerBound) * Self.rowHeight)
            ForEach(names[shown], id: \.self) { name in
                row(name, in: group, actions: actions)
                    .equatable()
                    // Both sides fixed: the stack never has to measure a row to place it.
                    .frame(width: PanelMetrics.flyoutWidth, height: Self.rowHeight)
            }
            Color.clear.frame(height: CGFloat(names.count - shown.upperBound) * Self.rowHeight)
        }
        .onScrollOffsetChange { offset in
            let row = Self.firstVisibleRow(at: offset, topInset: topInset)
            if row != firstVisibleRow { firstVisibleRow = row }
        }
    }

    static func firstVisibleRow(at offset: CGFloat, topInset: CGFloat) -> Int {
        max(Int(((offset - topInset) / rowHeight).rounded(.down)), 0)
    }

    /// The rows that exist: those on screen from `firstVisibleRow`, and `bufferRows` more
    /// at each end.
    static func window(firstVisibleRow: Int, count: Int, viewport: CGFloat) -> Range<Int> {
        let visible = Int((viewport / rowHeight).rounded(.up)) + 1
        let first = min(firstVisibleRow, max(count - visible, 0))
        return max(first - bufferRows, 0)..<min(first + visible + bufferRows, count)
    }

    private func row(_ name: String, in group: ProxyGroup?, actions: MemberRowActions) -> MemberRow {
        let canTest = model.isNode(name)
        if let group {
            // A member that is itself a group shows where it leads.
            let leadsTo = model.isGroup(name) ? model.pick(of: name).path.last : nil
            return MemberRow(
                name: name,
                caption: Self.caption(of: name, in: model, leadsTo: leadsTo),
                latency: model.latency(of: name),
                isSelected: group.kind.acceptsPick && group.selected == name,
                isSelectable: group.kind.acceptsPick,
                isPinned: group.pinned == name,
                canTest: canTest,
                isTesting: canTest && model.isTesting(name),
                isHoveredOverride: hoveredEntryID == name,
                actions: actions
            )
        }
        return MemberRow(
            name: name,
            caption: Self.caption(of: name, in: model),
            latency: model.globalLatency(of: name),
            isSelected: model.globalSelection == name,
            canTest: canTest,
            isTesting: canTest && model.isTesting(name),
            isHoveredOverride: hoveredEntryID == name,
            actions: actions
        )
    }

    private func actions(groupName: String?) -> MemberRowActions {
        let model = model
        return MemberRowActions(
            select: { name in
                if let groupName {
                    model.select(name, in: groupName)
                } else {
                    model.selectGlobal(name)
                }
            },
            test: { model.testNode($0) }
        )
    }

    /// The second line: the node's type and UDP, or how a member group picks and, when
    /// known, where it leads now.
    static func caption(of name: String, in model: MenuBarModel, leadsTo: String? = nil) -> String {
        let kind = captionText(for: model.caption(of: name))
        guard let leadsTo else { return kind }
        return "\(kind) → \(ProxyName.string(leadsTo))"
    }

    static func captionText(for caption: MenuBarModel.MemberCaption) -> String {
        switch caption {
        case .node(let type, let supportsUDP): supportsUDP ? "\(type) · UDP" : type
        case .group(let kind): kind.mihomoType
        case .none: ""
        }
    }
}

/// The empty search result, where the first name would start.
struct NoMatchingNodes: View {
    var body: some View {
        Text("No matching nodes", bundle: .module)
            .font(PanelFont.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, PanelMetrics.gutter)
            .frame(height: PanelMetrics.twoLineRowHeight)
    }
}

/// What a node row's clicks do, by the row's name. Rows compare without them: they are
/// built per list from the same group, so equal names always mean equal actions.
struct MemberRowActions {
    var select: (String) -> Void
    var test: (String) -> Void

    static let none = MemberRowActions(select: { _ in }, test: { _ in })
}

/// One proxy to pick, in a group or in 全局, in a flyout's row (`FlyoutRow`):
///
///     🇭🇰【亚洲】香港01丨直连
///     Shadowsocks · UDP                       📌 86 ms
///
/// The name verbatim from the gutter; the second line is the node's type as mihomo
/// reports it, or how a member that is a group picks and where it leads. No flag or rate
/// is pulled out of the name. The status area, centred on the row at the trailing
/// gutter: a pin on the node a person fixed in a url-test or fallback group, then the
/// delay. The current pick has the accent highlight and its name in the emphasis weight.
///
/// Under the pointer, a bolt replaces a node's delay and tests just this node; it sits
/// over the row, so its click never picks. While the node is under test, a spinner takes
/// the delay's place.
///
/// A value view: plain inputs, no model. `==` leaves out the actions and the row's own
/// hover state, so SwiftUI redraws it only when what it shows changes.
struct MemberRow: View, Equatable {
    let name: String
    let caption: String
    let latency: Latency?
    let isSelected: Bool
    /// Whether a click picks it. A load-balance group takes no pick: its rows show only
    /// the test button.
    var isSelectable = true
    var isPinned = false
    var canTest = true
    var isTesting = false
    var isHoveredOverride = false
    var actions = MemberRowActions.none
    @State private var isHovered = false

    static let testIcon = "bolt"

    static func == (lhs: MemberRow, rhs: MemberRow) -> Bool {
        lhs.name == rhs.name && lhs.caption == rhs.caption && lhs.latency == rhs.latency
            && lhs.isSelected == rhs.isSelected && lhs.isSelectable == rhs.isSelectable
            && lhs.isPinned == rhs.isPinned && lhs.canTest == rhs.canTest && lhs.isTesting == rhs.isTesting
            && lhs.isHoveredOverride == rhs.isHoveredOverride
    }

    var body: some View {
        #if DEBUG
            let _ = Self.countBody()
        #endif
        let showsHover = isHovered || isHoveredOverride
        let showsTest = showsHover && canTest && !isTesting
        Button {
            actions.select(name)
        } label: {
            FlyoutRow {
                ProxyName.text(name)
                    .font(isSelected ? PanelFont.rowEmphasis : PanelFont.row)
            } caption: {
                Text(verbatim: caption)
            } status: {
                delay(showsTest: showsTest)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover, isSelected: isSelected))
        .disabled(!isSelectable)
        .overlay(alignment: .trailing) {
            if showsTest {
                RowActionButton(systemName: Self.testIcon, label: Text("Test delay", bundle: .module)) {
                    actions.test(name)
                }
                .placedAsFlyoutStatusButton()
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text("Test delay", bundle: .module)) {
            if canTest { actions.test(name) }
        }
        .help(Text(verbatim: name))
    }

    /// The delay, or a spinner while it is measured, right-aligned in the delay column,
    /// with the pin just before it; a pin widens the column, so delays still line up.
    /// Under the test button the delay keeps its room, unseen, so nothing beside it moves.
    @ViewBuilder private func delay(showsTest: Bool) -> some View {
        HStack(spacing: PinMark.spacing) {
            if isPinned {
                PinMark()
            }
            if isTesting {
                SmallSpinner(label: Text("Test delay", bundle: .module))
            } else if let latency {
                LatencyText(latency: latency)
                    .opacity(showsTest ? 0 : 1)
            }
        }
        .frame(
            width: PanelMetrics.latencyColumn + (isPinned ? PinMark.width + PinMark.spacing : 0),
            alignment: .trailing)
    }

    #if DEBUG
        /// Counts this body for the panel benchmark (`MenuBarModel.benchmarkRowBodies`).
        private static func countBody() -> Bool {
            MenuBarModel.benchmarkRowBodies += 1
            return true
        }
    #endif
}

/// The node a person fixed in a url-test or fallback group, beside its delay.
struct PinMark: View {
    static let width: CGFloat = 10
    /// Between the pin and the delay.
    static let spacing: CGFloat = 4

    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: Self.width, height: PanelMetrics.firstLineHeight)
            .accessibilityLabel(Text("Pinned", bundle: .module))
    }
}

/// A node flyout's top row, level with the row that opened it: the search field, which
/// fills the row, then two small buttons: the sort order, which each click moves on, and a
/// delay test of every node the list shows, disabled while it shows none. It spans the
/// rows' names and status areas: from the gutter to the trailing gutter.
struct NodeToolbar: View {
    @Bindable var model: MenuBarModel
    let detail: MenuBarModel.Detail
    /// Whether the list shows a node to test (`MenuBarModel.listedNodeCount`).
    let canTestAll: Bool

    var body: some View {
        HStack(spacing: 4) {
            MemberSearchField(query: $model.memberQuery)
            let order = model.nodeOrder
            if let systemName = order.systemImage {
                RowActionButton(systemName: systemName, label: Text(verbatim: order.stateLabel)) {
                    model.cycleNodeOrder()
                }
            } else {
                RowActionButton(label: Text(verbatim: order.stateLabel), action: model.cycleNodeOrder) {
                    AlphabeticalSortGlyph()
                }
            }
            RowActionButton(
                systemName: MemberRow.testIcon, label: Text("Test delay", bundle: .module),
                isBusy: model.isTestingAll
            ) {
                model.testAll(in: detail)
            }
            .disabled(!canTestAll)
        }
        .padding(.leading, PanelMetrics.gutter)
        .padding(.trailing, PanelMetrics.gutter - RowActionButton.outset)
    }
}

/// The line pinned under a node flyout's list, between the gutters like the rows: on the
/// left how the group picks, how many nodes it has (or how many match the search) and
/// whether one is pinned; on the right the order. It never scrolls. When it is too long,
/// the way the group picks gives way first.
struct NodeFooterView: View {
    let footer: MenuBarModel.NodeFooter

    static let height: CGFloat = 16

    var body: some View {
        let leading = footer.leading
        HStack(spacing: 0) {
            Text(verbatim: leading[0])
                .lineLimit(1)
                .truncationMode(.tail)
            Text(verbatim: " · " + leading.dropFirst().joined(separator: " · "))
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
            Spacer(minLength: PanelMetrics.columnSpacing)
            Text(verbatim: footer.trailing)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .font(PanelFont.caption)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .frame(height: Self.height)
        .padding(.horizontal, PanelMetrics.gutter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: footer.text))
    }
}

/// Filters a node flyout as the person types, and takes the keyboard as it opens.
struct MemberSearchField: View {
    @Binding var query: String
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 26
    /// From the field's bottom to where the first node row starts: the divider under the
    /// toolbar, with room above and below it.
    static let bottomSpacing: CGFloat = 1 + 2 * DetailList.dividerSpacing

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(text: $query, prompt: Text("Search nodes", bundle: .module)) {
                Text("Search nodes", bundle: .module)
            }
            .textFieldStyle(.plain)
            .font(PanelFont.row)
            .focused($isFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear", bundle: .module))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(PanelColor.fill, in: .rect(cornerRadius: 7, style: .continuous))
        .onAppear { isFocused = true }
    }
}
