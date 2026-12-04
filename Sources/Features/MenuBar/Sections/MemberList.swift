import SwiftUI

/// An open group's members, filtered by the search field above them, in its flyout
/// (`DetailList`).
struct MemberList: View {
    let model: MenuBarModel
    let group: ProxyGroup
    let names: [String]
    var hoveredEntryID: String?

    var body: some View {
        if names.isEmpty {
            NoMatchingNodes()
        } else {
            let groupByName = Dictionary(uniqueKeysWithValues: model.groups.map { ($0.name, $0) })
            ForEach(names, id: \.self) { name in
                let memberGroup = groupByName[name]
                MemberRow(
                    model: model,
                    name: name,
                    latency: model.latency(of: name),
                    isSelected: group.selected == name,
                    isSelectable: group.kind.acceptsPick,
                    // A member that is itself a group shows where it leads.
                    pick: memberGroup != nil ? model.pick(of: name).path.last : nil,
                    canTest: model.isNode(name),
                    caption: Self.captionText(for: model.caption(of: name)),
                    isHoveredOverride: hoveredEntryID == name
                ) {
                    model.select(name, in: group.name)
                }
            }
        }
    }

    static func captionText(for caption: MenuBarModel.MemberCaption) -> String {
        switch caption {
        case .node(let type, let supportsUDP): supportsUDP ? "\(type) · UDP" : type
        case .group(let kind): kind.mihomoType
        case .none: ""
        }
    }
}

/// 全局's flyout: every proxy, the relay chain first, filtered by the search field.
struct GlobalMemberList: View {
    let model: MenuBarModel
    let names: [String]
    var hoveredEntryID: String?

    var body: some View {
        if names.isEmpty {
            NoMatchingNodes()
        } else {
            ForEach(names, id: \.self) { name in
                MemberRow(
                    model: model,
                    name: name,
                    latency: model.globalLatency(of: name),
                    isSelected: model.globalSelection == name,
                    canTest: model.isNode(name),
                    caption: MemberList.captionText(for: model.caption(of: name)),
                    isHoveredOverride: hoveredEntryID == name
                ) {
                    model.selectGlobal(name)
                }
            }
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
            .padding(.leading, PanelMetrics.gutter + PanelMetrics.titleInset)
            .frame(height: PanelMetrics.twoLineRowHeight)
    }
}

/// One proxy to pick, in a group or in 全局, two lines in the row grammar's columns:
///
///     ✓ 🇭🇰【亚洲】香港01丨直连               86 ms
///       Shadowsocks · UDP
///
/// The checkmark sits in the icon column, the name verbatim in the title column (exactly
/// under a group's name), the shared delay column at the end of the first line. The second
/// line is the node's type as mihomo reports it, or how a member that is a group picks. No
/// flag or rate is pulled out of the name.
///
/// Under the pointer, a bolt replaces a node's delay and tests just this node; it sits
/// over the row, so its click never picks. While the node is under test, a spinner takes
/// the delay's place.
struct MemberRow: View {
    let model: MenuBarModel
    let name: String
    let latency: Latency?
    let isSelected: Bool
    /// Whether a click picks it. A load-balance group takes no pick: its rows show only
    /// the test button.
    var isSelectable = true
    /// Where a member that is a group leads, shown after its name.
    var pick: String?
    var canTest: Bool?
    var caption: String?
    var isHoveredOverride = false
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        let showsHover = isHovered || isHoveredOverride
        let isTesting = model.isTesting(name)
        let nodeCanTest = canTest ?? model.isNode(name)
        let showsTest = showsHover && nodeCanTest && !isTesting
        let secondLine = caption ?? MemberList.captionText(for: model.caption(of: name))
        Button(action: select) {
            HStack(alignment: .top, spacing: PanelMetrics.columnSpacing) {
                SelectionMark(isOn: isSelected)
                    .frame(width: PanelMetrics.iconColumn, height: PanelMetrics.firstLineHeight)
                VStack(alignment: .leading, spacing: PanelMetrics.lineSpacing) {
                    HStack(spacing: PanelMetrics.columnSpacing) {
                        ProxyName.text(name)
                            .font(isSelected ? PanelFont.rowEmphasis : PanelFont.row)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(2)
                        Spacer(minLength: 0)
                        if let pick {
                            (Text(verbatim: "→ ") + ProxyName.text(pick))
                                .font(PanelFont.detail)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        delayColumn(isTesting: isTesting, showsTest: showsTest)
                    }
                    .frame(height: PanelMetrics.firstLineHeight)
                    Text(verbatim: secondLine)
                        .font(PanelFont.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: PanelMetrics.captionHeight)
                }
                Color.clear.frame(width: PanelMetrics.accessoryColumn, height: 1)
            }
            .padding(.vertical, PanelMetrics.twoLineVerticalPadding)
            .frame(height: PanelMetrics.twoLineRowHeight)
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover))
        .disabled(!isSelectable)
        .overlay(alignment: .topTrailing) {
            if showsTest {
                RowActionButton(systemName: Self.testIcon, label: Text("Test delay", bundle: .module)) {
                    model.testNode(name)
                }
                .padding(
                    .trailing,
                    PanelMetrics.gutter + PanelMetrics.accessoryColumn + PanelMetrics.columnSpacing
                        - RowActionButton.outset
                )
                .padding(
                    .top,
                    PanelMetrics.twoLineVerticalPadding + (PanelMetrics.firstLineHeight - RowActionButton.size) / 2)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text("Test delay", bundle: .module)) {
            if nodeCanTest { model.testNode(name) }
        }
        .help(Text(verbatim: name))
    }

    static let testIcon = "bolt"

    /// The delay, or a spinner while it is measured; the test button covers it on hover.
    @ViewBuilder private func delayColumn(isTesting: Bool, showsTest: Bool) -> some View {
        Group {
            if isTesting {
                SmallSpinner(label: Text("Test delay", bundle: .module))
            } else if let latency, !showsTest {
                LatencyText(latency: latency)
            }
        }
        .frame(width: PanelMetrics.latencyColumn, alignment: .trailing)
    }
}

/// A node flyout's top row, level with the row that opened it: the search field, which
/// fills the row, then two small buttons: the sort order, which each click moves on, and a
/// delay test of every node in the list. The row ends at the delay column's trailing edge.
struct NodeToolbar: View {
    @Bindable var model: MenuBarModel
    let detail: MenuBarModel.Detail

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
        }
        .padding(.leading, PanelMetrics.gutter + PanelMetrics.titleInset)
        .padding(
            .trailing,
            PanelMetrics.gutter + PanelMetrics.accessoryColumn + PanelMetrics.columnSpacing - RowActionButton.outset)
    }
}

/// The line pinned under a node flyout's list, in its title column: how the group picks,
/// how many nodes it has, whether one is pinned, and the order. It never scrolls. When it
/// is too long, the way the group picks gives way first.
struct NodeFooterView: View {
    let footer: MenuBarModel.NodeFooter

    static let height: CGFloat = 16

    var body: some View {
        let segments = footer.segments
        HStack(spacing: 0) {
            Text(verbatim: segments[0])
                .lineLimit(1)
                .truncationMode(.tail)
            Text(verbatim: " · " + segments.dropFirst().joined(separator: " · "))
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .font(PanelFont.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .padding(.leading, PanelMetrics.gutter + PanelMetrics.titleInset)
        .padding(.trailing, PanelMetrics.gutter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: footer.text))
    }
}

/// Filters a node flyout as the person types, and takes the keyboard as it opens.
struct MemberSearchField: View {
    @Binding var query: String
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 26
    static let bottomSpacing: CGFloat = 4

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
