import SwiftUI

/// 规则's row in the middle: 代理组, how many groups there are, and › to the groups'
/// flyout (`ProxyGroupList`). The hero already shows where traffic leaves. It stays
/// highlighted while that flyout shows, at either of its levels.
struct ProxyGroupsRow: View {
    let model: MenuBarModel
    let scroll: MiddleScrollState

    static let icon = "square.stack.3d.up"

    var body: some View {
        Button {
            model.toggleDetail(.groups, anchor: scroll.anchor(for: .groups))
        } label: {
            ListRow(accessory: .chevron) {
                RowIcon(systemName: Self.icon)
            } title: {
                Text("Proxy Groups", bundle: .module).font(PanelFont.row)
            } value: {
                Text("\(model.groups.count) groups", bundle: .module).monospacedDigit()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: model.detail?.flyout == .groups))
        .reportsRowTop(.groups, to: scroll)
        .disabled(!model.isCoreRunning)
        .opacity(model.isCoreRunning ? 1 : 0.55)
    }
}

/// The groups' flyout's first level: every group in the subscription's order, one row
/// each. Every row starts with its type's badge at the gutter, so every name starts at
/// one place. A group's row pushes its nodes in place of this list.
struct ProxyGroupList: View {
    let model: MenuBarModel

    var body: some View {
        let actions = GroupRowActions(model: model)
        VStack(spacing: 0) {
            ForEach(model.groups) { group in
                GroupRow(
                    summary: GroupSummary(model: model, group: group), actions: actions
                )
                .equatable()
            }
        }
        .disabled(!model.isCoreRunning)
        .opacity(model.isCoreRunning ? 1 : 0.55)
    }
}

/// What a group row's click does: push the group's nodes.
struct GroupRowActions {
    let model: MenuBarModel

    func open(_ name: String) { model.showGroup(name) }
}

/// A group's row in the groups' flyout, on one line: its type's badge at the gutter, then
/// its name verbatim. When a person fixed a url-test or fallback group's pick, its badge
/// is drawn inverted. Then its state in the secondary colour: the current pick
/// verbatim, 跟随 <group>, 直连 / 拒绝, or a relay's path; then the delay in the delay
/// column, and ›. The state gives way first, down to `stateFloor`, then the name.
/// Load-balance has no single pick, so its row is just the name and ›.
///
///     节点选择                    🇭🇰【亚洲】香港 01 | V6   86 ms  ›
struct GroupRow: View, Equatable {
    let summary: GroupSummary
    let actions: GroupRowActions

    /// How narrow the state gets before the name starts to give way.
    static let stateFloor: CGFloat = 60

    static func == (lhs: GroupRow, rhs: GroupRow) -> Bool {
        lhs.summary == rhs.summary
    }

    var body: some View {
        Button {
            actions.open(summary.name)
        } label: {
            ListRow(
                latency: summary.latency, accessory: .chevron, iconWidth: GroupTypeBadgeView.size
            ) {
                GroupTypeBadgeView(kind: summary.kind, isFixed: summary.isFixed)
            } title: {
                Text(verbatim: summary.name)
                    .font(PanelFont.row)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } value: {
                if let state = summary.state {
                    ShrinksToFloor(floor: Self.stateFloor) {
                        stateText(state)
                    }
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle())
        .accessibilityLabel(Text(verbatim: summary.name))
        .accessibilityValue(accessibilityValue)
        .help(tooltip)
    }

    private func stateText(_ state: GroupSummary.State) -> Text {
        switch state {
        case .pick(let name): ProxyName.text(name)
        case .follows(let group): Text("Follows \(group)", bundle: .module)
        case .path(let path): Text(verbatim: path)
        }
    }

    private var accessibilityValue: Text {
        var parts = [Text(verbatim: summary.kind.mihomoType)]
        if let state = summary.state { parts.append(stateText(state)) }
        if summary.isFixed { parts.append(Text("Fixed", bundle: .module)) }
        if let latency = summary.latency { parts.append(LatencyText.label(latency)) }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(verbatim: ", ") + $1 }
    }

    private var tooltip: Text {
        guard summary.isFixed else { return Text(verbatim: summary.name) }
        return Text(verbatim: summary.name + "\n") + Text("Fixed; automatic selection paused", bundle: .module)
    }
}

/// A group's type in a small square: its first letter on a grey fill, never in colour. A
/// group a person fixed is drawn inverted (a label-coloured square, the letter in the
/// panel's base). Its tooltip is mihomo's type.
struct GroupTypeBadgeView: View {
    let kind: GroupKind
    let isFixed: Bool

    static let size: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Text(verbatim: String(kind.mihomoType.prefix(1)))
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(isFixed ? AnyShapeStyle(PanelColor.solidBase) : AnyShapeStyle(.secondary))
            .frame(width: Self.size, height: Self.size)
            .background { shape.fill(isFixed ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelColor.fillStrong)) }
            .help(Text(verbatim: kind.mihomoType))
            .accessibilityHidden(true)
    }
}

/// Lays out its one view at the width offered, but never narrower than `floor` (or its
/// own width, when that is less), so a row's state keeps a readable stub while the name
/// beside it gives way. A plain `minWidth` frame would pad a short state out to the floor.
private struct ShrinksToFloor: Layout {
    let floor: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        let width = proposal.width.map { min(max($0, min(ideal.width, floor)), ideal.width) } ?? ideal.width
        return view.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// What a group row shows, worked out once from the model so the row compares cheaply.
struct GroupSummary: Equatable {
    /// A group row's state, after its name.
    enum State: Equatable {
        /// The node or built-in the group ends at, verbatim (DIRECT and REJECT translated).
        case pick(String)
        /// The group it points at, which carries the delay on its own row.
        case follows(String)
        /// A relay's members in order, "A → B → C".
        case path(String)
    }

    let name: String
    let kind: GroupKind
    /// nil for load-balance, and for a group with no pick yet.
    let state: State?
    /// A person fixed the pick of a url-test or fallback group (mihomo's `fixed`).
    let isFixed: Bool
    let latency: Latency?

    init(model: MenuBarModel, group: ProxyGroup) {
        name = group.name
        kind = group.kind
        isFixed = group.kind.pins && group.pinned != nil
        switch group.kind {
        case .loadBalance:
            state = nil
            latency = nil
        case .relay:
            let members = group.members.filter { !ProxyName.isInfoEntry($0) }
            state = .path(members.joined(separator: " → "))
            let hops = members.map { model.latency(of: $0) }
            latency = hops.isEmpty || hops.contains(nil) ? nil : hops.compactMap(\.self).reduce(.milliseconds(0), +)
        case .select, .urlTest, .fallback:
            let pick = model.pick(of: group.name)
            guard let first = pick.path.first, let last = pick.path.last else {
                state = nil
                latency = nil
                return
            }
            if model.isGroup(first) {
                state = .follows(first)
                latency = nil
            } else {
                state = .pick(last)
                latency = pick.latency
            }
        }
    }
}

/// 全局's part of the middle, in place of the groups: 节点, the pick verbatim with its
/// delay, and › to a flyout of every node.
struct GlobalNodeRow: View {
    let model: MenuBarModel
    let scroll: MiddleScrollState

    static let icon = "globe"

    var body: some View {
        let isOpen = model.detail == .global
        Button {
            model.toggleDetail(.global, anchor: scroll.anchor(for: .global))
        } label: {
            ListRow(latency: model.globalLatency(of: model.globalSelection), accessory: .chevron) {
                RowIcon(systemName: Self.icon)
            } title: {
                Text("Node", bundle: .module)
                    .font(PanelFont.row)
                    .fixedSize()
            } value: {
                ProxyName.text(model.globalSelection)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen))
        .accessibilityValue(ProxyName.text(model.globalSelection))
        .help(Text(verbatim: model.globalSelection))
        .reportsRowTop(.global, to: scroll)
        .disabled(!model.isCoreRunning)
        .opacity(model.isCoreRunning ? 1 : 0.55)
    }
}
