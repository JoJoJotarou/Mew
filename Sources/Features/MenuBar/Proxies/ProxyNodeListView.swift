import AppKitBridge
import DesignSystem
import Mihomo
import SwiftUI

/// Level 2 of the `.groups` flyout: a pushed group's header, optional search field,
/// policies/sub-groups above an inset hairline, and selectable/testable nodes below.
struct ProxyNodeListView: View {
    @Bindable var model: MenuBarModel
    let groupName: String
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let group = model.group(named: groupName)
        let kind = group.flatMap { ProxyGroupKind(mihomoType: $0.type) }
        let showsSearch = model.showsSearch(inGroup: groupName)
        let totalCount = model.totalMemberCount(ofGroup: groupName)
        let members = model.listedMembers(ofGroup: groupName)
        let dividerAt = model.policyDividerIndex(in: members)
        let testableCount = model.testableMemberCount(ofGroup: groupName)

        VStack(spacing: 0) {
            NodeListHeader(
                model: model,
                groupName: groupName,
                kind: kind,
                isPinned: kind?.canPin == true && group?.pinnedMember != nil,
                memberCount: showsSearch ? nil : totalCount,
                canTestAll: testableCount > 0
            )
            .padding(.top, ProxyFlyoutLayout.topPadding)
            .padding(.bottom, showsSearch ? ProxyFlyoutLayout.headerSearchSpacing : ProxyFlyoutLayout.dividerSpacing)

            if showsSearch {
                MemberSearchField(
                    query: $model.memberQuery,
                    memberCount: totalCount,
                    isFocused: $isSearchFocused
                )
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, ProxyFlyoutLayout.dividerSpacing)
                .onChange(of: model.searchFocusRequestID) { _, _ in
                    isSearchFocused = true
                }
            }

            Hairline()

            ProxyMemberScrollList(
                model: model,
                groupName: groupName,
                members: members,
                dividerAt: dividerAt,
                group: group,
                isSelectable: kind?.acceptsPick ?? false
            )
        }
    }
}

/// Shared scrollable node/policy member list used by both group and Global flyouts.
struct ProxyMemberScrollList: View {
    let model: MenuBarModel
    let groupName: String
    let members: [String]
    let dividerAt: Int?
    let group: ProxyNode?
    let isSelectable: Bool

    var body: some View {
        ScrollView {
            Group {
                if members.isEmpty {
                    Text("No matching nodes", bundle: .module)
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Metrics.gutter)
                        .frame(height: Metrics.rowHeight)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(members, id: \.self) { member in
                            nodeRow(for: member)
                                .equatable()
                                .frame(width: Metrics.flyoutWidth, height: Metrics.rowHeight)
                        }
                    }
                    .background(alignment: .top) {
                        if let dividerAt {
                            Hairline()
                                .offset(y: CGFloat(dividerAt) * Metrics.rowHeight - 0.5)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .padding(.top, ProxyFlyoutLayout.dividerSpacing)
            .padding(.bottom, ProxyFlyoutLayout.bottomPadding)
            .scrollBarWithoutTrack()
        }
    }

    private func nodeRow(for member: String) -> ProxyNodeRow {
        let isBuiltIn = ProxyName.builtInPolicies.contains(member)
        let isSubGroup = model.isGroup(member)
        let canTest = !isBuiltIn && !isSubGroup
        let isSelected = isSelectable && group?.activeMember == member
        let isPinnedSelection = isSelectable && group?.pinnedMember == member
        let isFocused =
            model.keyboard.isFlyoutOpen
            && model.keyboard.flyoutFocusedRowID == PanelRowID.node(member)

        return ProxyNodeRow(
            name: member,
            caption: caption(for: member),
            latency: isBuiltIn ? nil : model.latency(of: member),
            showsDelay: !isBuiltIn,
            isSelected: isSelected,
            isSelectable: isSelectable,
            isPinnedSelection: isPinnedSelection,
            canTest: canTest,
            isTesting: canTest && model.isTesting(member),
            isFocused: isFocused,
            onSelect: { model.selectMember(member, inGroup: groupName) },
            onTest: { model.testNode(member) }
        )
    }

    private func caption(for member: String) -> String {
        guard let node = model.nodesByName[member] else { return "" }
        if node.isGroup {
            if let picked = model.pickPath(of: member).last {
                return "\(node.type) → \(ProxyName.string(picked))"
            }
            return node.type
        }
        if ProxyName.builtInPolicies.contains(member) {
            return ""
        }
        return node.udp ? "\(node.type) · UDP" : node.type
    }
}

/// Header for Level 2: back button, group title + kind/count, and unpin / sort / test-all icon buttons.
private struct NodeListHeader: View {
    let model: MenuBarModel
    let groupName: String
    let kind: ProxyGroupKind?
    let isPinned: Bool
    let memberCount: Int?
    let canTestAll: Bool

    var body: some View {
        let isFlyoutOpen = model.keyboard.isFlyoutOpen
        let focusedID = model.keyboard.flyoutFocusedRowID
        HStack(spacing: 4) {
            HeaderIconButton(
                label: Text("Back to Proxy Groups", bundle: .module),
                tooltip: Text("Return to the list of proxy groups", bundle: .module),
                action: { model.popGroup() }
            ) {
                Image(systemName: "chevron.left")
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: groupName)
                    .font(Typography.rowEmphasis)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let kind {
                    Text(verbatim: kindLabel(kind, memberCount: memberCount))
                        .font(Typography.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .help(Text(verbatim: groupName))

            if isPinned {
                HeaderIconButton(
                    label: Text("Resume Auto", bundle: .module),
                    tooltip: Text("Pinned. Click to let the group choose automatically", bundle: .module),
                    isKeyboardFocused: isFlyoutOpen && focusedID == PanelRowID.nodeHeaderUnpin,
                    action: { model.unpinGroup(groupName) }
                ) {
                    Image(systemName: "pin.slash")
                }
            }

            NodeOrderButton(
                model: model,
                isKeyboardFocused: isFlyoutOpen && focusedID == PanelRowID.nodeHeaderSort
            )

            HeaderIconButton(
                label: Text("Test All Delays", bundle: .module),
                tooltip: Text("Test delay for all nodes in this group", bundle: .module),
                isBusy: model.isTestingAll,
                isKeyboardFocused: isFlyoutOpen && focusedID == PanelRowID.nodeHeaderTestAll,
                action: { model.testAll(inGroup: groupName) }
            ) {
                Image(systemName: "bolt")
            }
            .disabled(!canTestAll)
        }
        .padding(.leading, Metrics.gutter - HeaderButtonMetrics.outset)
        .padding(.trailing, Metrics.gutter - HeaderButtonMetrics.outset)
        .frame(height: Metrics.rowHeight)
    }

    private func kindLabel(_ kind: ProxyGroupKind, memberCount: Int?) -> String {
        if let memberCount {
            return "\(kind.mihomoType) · \(memberCount)"
        }
        return kind.mihomoType
    }
}

enum HeaderButtonMetrics {
    static let outset: CGFloat = 4
}

/// Sort-order cycle icon button shared across group and Global node list headers.
struct NodeOrderButton: View {
    let model: MenuBarModel
    var isKeyboardFocused = false

    var body: some View {
        let order = model.nodeOrder
        HeaderIconButton(
            label: Text(verbatim: order.stateLabel),
            tooltip: Text(verbatim: order.tooltipLabel),
            isKeyboardFocused: isKeyboardFocused,
            action: model.cycleNodeOrder
        ) {
            if let systemImage = order.systemImage {
                Image(systemName: systemImage)
            } else {
                AlphabeticalSortGlyph()
            }
        }
        .accessibilityHint(Text(verbatim: order.tooltipLabel))
    }
}

/// 20x20 header/status icon button with `Radius.iconButtonWash` hover background and optional spinner.
struct HeaderIconButton<Glyph: View>: View {
    let label: Text
    let tooltip: Text
    var isBusy = false
    var isKeyboardFocused = false
    let action: () -> Void
    @ViewBuilder let glyph: () -> Glyph

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.iconButtonWash, style: .continuous)
        Button(action: action) {
            ZStack {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    glyph()
                        .font(Typography.iconButtonGlyph)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: Metrics.iconButton, height: Metrics.iconButton)
            .background {
                if (isHovered || isKeyboardFocused) && !isBusy {
                    shape.fill(Color(nsColor: .secondarySystemFill))
                }
            }
            .overlay {
                FocusRingOverlay(shape: shape, isFocused: isKeyboardFocused && !isBusy)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(isBusy)
        .opacity(isEnabled || isBusy ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(tooltip)
    }
}

/// 26 pt search field shown in groups at or above `nodeSearchThreshold` and in the Global header.
struct MemberSearchField: View {
    @Binding var query: String
    let memberCount: Int
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Typography.iconButtonGlyph)
                .foregroundStyle(.secondary)

            let prompt = Text("Search \(memberCount) nodes…", bundle: .module)
            TextField(text: $query, prompt: prompt) {
                prompt
            }
            .textFieldStyle(.plain)
            .font(Typography.row)
            .focused(isFocused)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Typography.iconButtonGlyph)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear", bundle: .module))
                .help(Text("Clear the node filter", bundle: .module))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Metrics.searchFieldHeight)
        .background(
            Color(nsColor: .tertiarySystemFill),
            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        )
    }
}

/// Single node/policy row (28 pt): gutter-aligned name, 3x14 pt accent bar when selected,
/// right-aligned 46 pt delay column, and hover/focus single-node test button.
struct ProxyNodeRow: View, Equatable {
    let name: String
    let caption: String
    let latency: ProxyLatency?
    let showsDelay: Bool
    let isSelected: Bool
    let isSelectable: Bool
    let isPinnedSelection: Bool
    let canTest: Bool
    let isTesting: Bool
    let isFocused: Bool
    let onSelect: () -> Void
    let onTest: () -> Void

    @State private var isHovered = false

    static func == (lhs: ProxyNodeRow, rhs: ProxyNodeRow) -> Bool {
        lhs.name == rhs.name
            && lhs.caption == rhs.caption
            && lhs.latency == rhs.latency
            && lhs.showsDelay == rhs.showsDelay
            && lhs.isSelected == rhs.isSelected
            && lhs.isSelectable == rhs.isSelectable
            && lhs.isPinnedSelection == rhs.isPinnedSelection
            && lhs.canTest == rhs.canTest
            && lhs.isTesting == rhs.isTesting
            && lhs.isFocused == rhs.isFocused
    }

    var body: some View {
        let showsActiveRow = isHovered || isFocused
        let showsTestButton = showsActiveRow && canTest && !isTesting

        Group {
            if isSelectable {
                Button(action: onSelect) {
                    rowLabel(showsTestButton: showsTestButton)
                }
                .buttonStyle(NodeRowButtonStyle(isSelectable: true, isHovered: isHovered, isFocused: isFocused))
            } else {
                rowLabel(showsTestButton: showsTestButton)
                    .padding(.horizontal, Metrics.gutter)
                    .frame(height: Metrics.rowHeight)
                    .contentShape(.rect)
                    .background {
                        if showsActiveRow {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .fill(Color(nsColor: .tertiarySystemFill))
                                .padding(.horizontal, Metrics.rowHighlightInset)
                        }
                    }
            }
        }
        .overlay(alignment: .leading) {
            if isSelected {
                FlyoutSelectionBar()
            }
        }
        .overlay(alignment: .trailing) {
            if showsTestButton {
                HeaderIconButton(
                    label: Text("Test Delay", bundle: .module),
                    tooltip: Text("Measure this node’s response latency", bundle: .module),
                    action: onTest
                ) {
                    Image(systemName: "bolt")
                }
                .padding(.trailing, Metrics.gutter - HeaderButtonMetrics.outset)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ProxyName.text(name))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .optionalPinnedHint(isPinnedSelection)
        .optionalTestDelayAction(enabled: canTest, action: onTest)
        .help(Text(verbatim: tooltipText))
    }

    private func rowLabel(showsTestButton: Bool) -> some View {
        HStack(spacing: Metrics.columnSpacing) {
            ProxyName.text(name)
                .font(Typography.row)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            delaySlot(showsTestButton: showsTestButton)
        }
    }

    @ViewBuilder
    private func delaySlot(showsTestButton: Bool) -> some View {
        Group {
            if isTesting {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel(Text("Testing delay", bundle: .module))
                    .frame(width: Metrics.delayColumn, alignment: .trailing)
            } else if showsDelay {
                ProxyDelayView(latency: latency)
                    .opacity(showsTestButton ? 0 : 1)
            }
        }
    }

    private var tooltipText: String {
        let displayName = ProxyName.string(name)
        return caption.isEmpty ? displayName : "\(displayName)\n\(caption)"
    }

    private var accessibilityValue: Text {
        var parts: [Text] = []
        if !caption.isEmpty {
            parts.append(Text(verbatim: caption))
        }
        if isPinnedSelection {
            parts.append(Text("Pinned", bundle: .module))
        }
        if showsDelay {
            if let latency {
                parts.append(latency.label)
            } else {
                parts.append(Text("Untested", bundle: .module))
            }
        }
        guard let first = parts.first else { return Text(verbatim: "") }
        return parts.dropFirst().reduce(first) { $0 + Text(verbatim: ", ") + $1 }
    }
}

/// Row button style for proxy nodes: highlights hover/focus (and press when selectable)
/// without dimming `LoadBalance` rows.
private struct NodeRowButtonStyle: ButtonStyle {
    let isSelectable: Bool
    let isHovered: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = isSelectable && configuration.isPressed
        let showHighlight = isHovered || isFocused || isPressed
        let fillColor =
            isPressed
            ? Color(nsColor: .secondarySystemFill)
            : Color(nsColor: .tertiarySystemFill)

        configuration.label
            .padding(.horizontal, Metrics.gutter)
            .frame(height: Metrics.rowHeight)
            .contentShape(.rect)
            .background {
                if showHighlight {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(fillColor)
                        .padding(.horizontal, Metrics.rowHighlightInset)
                }
            }
            .focusable(false)
    }
}

extension View {
    @ViewBuilder
    fileprivate func optionalPinnedHint(_ isPinned: Bool) -> some View {
        if isPinned {
            accessibilityHint(Text("Click to resume automatic selection", bundle: .module))
        } else {
            self
        }
    }

    @ViewBuilder
    fileprivate func optionalTestDelayAction(enabled: Bool, action: @escaping () -> Void) -> some View {
        if enabled {
            accessibilityAction(named: Text("Test Delay", bundle: .module), action)
        } else {
            self
        }
    }
}
