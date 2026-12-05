import AppKitBridge
import Observation
import SwiftUI

/// A node flyout's rows: a group's members or 全局's proxies, as `DetailList` lists them:
/// the policies first, then an inset hairline, then the nodes (`MenuBarModel.ordered`).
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
    /// The first node's row when policies come before it: the divider sits on its top
    /// edge, taking no room, so every row stays one height and a capped list always ends
    /// on a whole row.
    let dividerAt: Int?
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
    static let rowHeight = PanelMetrics.rowHeight

    /// `initialOffset` is where the list opens (`DetailList.initialOffset`).
    init(
        model: MenuBarModel, detail: MenuBarModel.Detail, names: [String], dividerAt: Int?, hoveredEntryID: String?,
        viewportHeight: CGFloat, topInset: CGFloat, initialOffset: CGFloat
    ) {
        self.model = model
        self.detail = detail
        self.names = names
        self.dividerAt = dividerAt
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
        // Under the rows, centred on the boundary: a hovered row's highlight covers it.
        .background(alignment: .top) {
            if let dividerAt {
                Hairline()
                    .offset(y: CGFloat(dividerAt) * Self.rowHeight - 0.5)
            }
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

    private func row(_ name: String, in group: ProxyGroup?, actions: MemberRowActions)
        -> MemberRow
    {
        let canTest = model.isNode(name)
        if let group {
            return MemberRow(
                name: name,
                caption: Self.caption(of: name, in: model),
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

    /// A member's protocol: the node's type and UDP, or how a member group picks and,
    /// when known, where it leads now. The row's tooltip shows it under the name; VoiceOver
    /// reads it as the row's value.
    static func caption(of name: String, in model: MenuBarModel) -> String {
        let kind = captionText(for: model.caption(of: name))
        guard model.isGroup(name), let leadsTo = model.pick(of: name).path.last else { return kind }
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
            .frame(height: NodeRows.rowHeight)
    }
}

/// What a node row's clicks do, by the row's name. Rows compare without them: they are
/// built per list from the same group, so equal names always mean equal actions.
struct MemberRowActions {
    var select: (String) -> Void
    var test: (String) -> Void

    static let none = MemberRowActions(select: { _ in }, test: { _ in })
}

/// One proxy to pick, in a group or in 全局, on one line like a native menu item:
///
///     ✓ 🇭🇰【亚洲】香港01丨直连                       86 ms
///
/// The name starts at the gutter, verbatim, truncating at its tail; then the status
/// area at the trailing gutter: the delay. The current pick is marked by a short accent
/// bar (`FlyoutSelectionBar`) inside the row's highlight, before the name; it takes no
/// room, so nothing moves. The pick has no background of its own; hover keeps the normal
/// highlight. A node a person fixed in a url-test or fallback group is
/// that group's checked row, so it has no mark of its own; the nav bar says the group is
/// fixed. The node's protocol is not drawn: the tooltip shows it under the full name, and
/// VoiceOver reads it (and Fixed) as the row's value.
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
            && lhs.isSelected == rhs.isSelected
            && lhs.isSelectable == rhs.isSelectable && lhs.isPinned == rhs.isPinned && lhs.canTest == rhs.canTest
            && lhs.isTesting == rhs.isTesting && lhs.isHoveredOverride == rhs.isHoveredOverride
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
            HStack(spacing: PanelMetrics.columnSpacing) {
                ProxyName.text(name)
                    .font(PanelFont.row)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                delay(showsTest: showsTest)
            }
            .frame(height: NodeRows.rowHeight)
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover))
        .disabled(!isSelectable)
        .overlay(alignment: .leading) {
            if isSelected {
                FlyoutSelectionBar(height: FlyoutSelectionBar.rowHeight, contentStart: PanelMetrics.gutter)
            }
        }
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
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text("Test delay", bundle: .module)) {
            if canTest { actions.test(name) }
        }
        .help(Text(verbatim: Self.tooltip(name: name, caption: caption)))
    }

    private var accessibilityValue: Text {
        guard isPinned else { return Text(verbatim: caption) }
        let fixed = Text("Fixed", bundle: .module)
        return caption.isEmpty ? fixed : Text(verbatim: caption + ", ") + fixed
    }

    /// The full name, then the protocol on its own line when there is one.
    static func tooltip(name: String, caption: String) -> String {
        caption.isEmpty ? name : name + "\n" + caption
    }

    /// The delay, or a spinner while it is measured, right-aligned in the delay column.
    /// Under the test button the delay keeps its room, unseen, so nothing beside it moves.
    @ViewBuilder private func delay(showsTest: Bool) -> some View {
        Group {
            if isTesting {
                SmallSpinner(label: Text("Test delay", bundle: .module))
            } else if let latency {
                LatencyText(latency: latency)
                    .opacity(showsTest ? 0 : 1)
            }
        }
        .frame(width: PanelMetrics.latencyColumn, alignment: .trailing)
    }

    #if DEBUG
        /// Counts this body for the panel benchmark (`MenuBarModel.benchmarkRowBodies`).
        private static func countBody() -> Bool {
            MenuBarModel.benchmarkRowBodies += 1
            return true
        }
    #endif
}

/// A node list's navigation bar, at the flyout's top: ‹ back to the groups, the group's
/// name verbatim with how it picks dimmed after it (and how many members it has when no
/// search field says so), the name truncating first; then, at the trailing gutter, a pin
/// (恢复自动) while a person has fixed a url-test or fallback group's pick, the sort
/// order, which each click moves on, and a delay test of every node the list shows,
/// disabled while it shows none.
///
/// 全局 opens from the panel and has no title or back: its one row holds the search
/// field (none below `MenuBarModel.searchHiddenBelow` members) and the sort and test buttons.
struct NodeListHeader: View {
    @Bindable var model: MenuBarModel
    let detail: MenuBarModel.Detail
    /// Whether the list shows a node to test (`MenuBarModel.listedNodeCount`).
    let canTestAll: Bool
    /// The members it lists, said after the type when no search field says it.
    var memberCount: Int?

    static let height = PanelMetrics.rowHeight
    static let backIcon = "chevron.left"
    /// 恢复自动: the pin says the group is fixed; a click unfixes it.
    /// Outlined like the sort and bolt beside it: a filled pin weighs more at the same size.
    static let resumeAutoIcon = "pin"

    var body: some View {
        HStack(spacing: 4) {
            if detail == .global {
                if model.showsSearch(in: detail) {
                    MemberSearchField(query: $model.memberQuery, memberCount: model.memberCounts(of: detail).members)
                } else {
                    Spacer(minLength: 0)
                }
            } else {
                groupTitle
            }
            if let fixedGroup = Self.fixedGroup(of: detail, in: model) {
                RowActionButton(
                    systemName: Self.resumeAutoIcon, label: Text("Resume Auto", bundle: .module),
                    tooltip: Text("Fixed. Click to let the group choose automatically", bundle: .module)
                ) {
                    model.unpin(fixedGroup)
                }
            }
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
        // The buttons' washes reach past the gutters, so their glyphs line up with the text.
        .padding(.leading, detail == .global ? PanelMetrics.gutter : PanelMetrics.gutter - RowActionButton.outset)
        .padding(.trailing, PanelMetrics.gutter - RowActionButton.outset)
        .frame(height: Self.height)
    }

    /// The dimmed words after the name: "Selector", and " · 6" after it with the count.
    static func kindLabel(_ kind: GroupKind, memberCount: Int?) -> String {
        var parts = [kind.mihomoType]
        if let memberCount { parts.append("\(memberCount)") }
        return parts.joined(separator: " · ")
    }

    /// The group the list shows when a person has fixed its pick (a url-test or fallback
    /// group with a pin), which 恢复自动 unfixes.
    static func fixedGroup(of detail: MenuBarModel.Detail, in model: MenuBarModel) -> String? {
        guard case .group(let name) = detail, let group = model.group(named: name),
            group.kind.pins, group.pinned != nil
        else { return nil }
        return group.name
    }

    /// ‹ back, then the group's name and kind.
    @ViewBuilder private var groupTitle: some View {
        RowActionButton(systemName: Self.backIcon, label: Text("Back to Proxy Groups", bundle: .module)) {
            model.showGroups()
        }
        if case .group(let name) = detail, let group = model.group(named: name) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProxyName.text(group.name)
                    .font(PanelFont.rowEmphasis)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: Self.kindLabel(group.kind, memberCount: memberCount))
                    .font(PanelFont.detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .help(Text(verbatim: group.name))
        }
    }
}

/// Filters a node flyout as the person types, and takes the keyboard as it opens. It
/// fills the width its caller gives it (the rows' names and status areas, gutter to
/// gutter, in a group's list) and says how many members it searches.
struct MemberSearchField: View {
    @Binding var query: String
    /// The members the list holds with nothing searched.
    let memberCount: Int
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 26

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            let prompt = Text("Search \(memberCount) nodes…", bundle: .module)
            TextField(text: $query, prompt: prompt) {
                prompt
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
