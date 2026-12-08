import AppKitBridge
import DesignSystem
import Mihomo
import SwiftUI

/// Level 1 of the `.groups` flyout: lists proxy groups in subscription order.
struct ProxyGroupsFlyoutView: View {
    let model: MenuBarModel

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if model.proxyGroups.isEmpty {
                    Text("No proxy groups", bundle: .module)
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Metrics.gutter)
                        .frame(height: Metrics.rowHeight)
                } else {
                    ForEach(model.proxyGroups, id: \.name) { group in
                        let kind = ProxyGroupKind(mihomoType: group.type) ?? .select
                        let isPinned = kind.canPin && group.pinnedMember != nil
                        let pickedName = kind.acceptsPick ? group.activeMember : nil
                        let latency = kind.acceptsPick ? model.latency(of: group.name) : nil
                        let isFocused =
                            model.keyboard.isFlyoutOpen
                            && model.keyboard.flyoutFocusedRowID == PanelRowID.group(group.name)

                        ProxyGroupRow(
                            name: group.name,
                            kind: kind,
                            isPinned: isPinned,
                            pickedName: pickedName,
                            latency: latency,
                            isFocused: isFocused
                        ) {
                            model.pushGroup(group.name)
                        }
                        .equatable()
                    }
                }
            }
            .padding(.top, ProxyFlyoutLayout.topPadding)
            .padding(.bottom, ProxyFlyoutLayout.bottomPadding)
            .scrollBarWithoutTrack()
        }
    }
}

/// One proxy group row in Level 1: badge, group name, current pick (Q7=A direct name),
/// right-aligned 46 pt delay column, and disclosure chevron.
struct ProxyGroupRow: View, Equatable {
    let name: String
    let kind: ProxyGroupKind
    let isPinned: Bool
    let pickedName: String?
    let latency: ProxyLatency?
    let isFocused: Bool
    let action: () -> Void

    static let stateFloor: CGFloat = 60

    static func == (lhs: ProxyGroupRow, rhs: ProxyGroupRow) -> Bool {
        lhs.name == rhs.name
            && lhs.kind == rhs.kind
            && lhs.isPinned == rhs.isPinned
            && lhs.pickedName == rhs.pickedName
            && lhs.latency == rhs.latency
            && lhs.isFocused == rhs.isFocused
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                GroupTypeBadge(kind: kind, isPinned: isPinned)
                Text(verbatim: name)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(2)
                Spacer(minLength: 0)
                if let pickedName, !pickedName.isEmpty {
                    ShrinksToFloor(floor: Self.stateFloor) {
                        ProxyName.text(pickedName)
                            .font(Typography.detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .layoutPriority(1)
                }
                if kind.acceptsPick {
                    ProxyDelayView(latency: latency)
                }
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(Text("Opens nodes in this group", bundle: .module))
        .help(tooltip)
    }

    private var accessibilityLabel: Text {
        var parts = [Text(verbatim: name), Text(verbatim: kind.mihomoType)]
        if isPinned {
            parts.append(Text("Pinned", bundle: .module))
        }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text(verbatim: ", ") + $1 }
    }

    private var accessibilityValue: Text {
        var parts: [Text] = []
        if let pickedName, !pickedName.isEmpty {
            parts.append(ProxyName.text(pickedName))
        }
        if kind.acceptsPick {
            if let latency {
                parts.append(latency.label)
            } else {
                parts.append(Text("Untested", bundle: .module))
            }
        }
        guard let first = parts.first else { return Text(verbatim: "") }
        return parts.dropFirst().reduce(first) { $0 + Text(verbatim: ", ") + $1 }
    }

    private var tooltip: Text {
        guard isPinned else { return Text(verbatim: name) }
        return Text(verbatim: name + "\n")
            + Text("Pinned; automatic selection paused", bundle: .module)
    }
}

/// Shrinks a state label down to `floor` (or its ideal width if smaller) before the group
/// name beside it yields.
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
