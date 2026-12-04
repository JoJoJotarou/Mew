import SwiftUI

/// 规则's row in the middle: 代理组, which unfolds every group under itself
/// (`ProxyGroupList`). Folded, it shows only how many groups there are: the hero already
/// shows where traffic leaves.
struct ProxyGroupsRow: View {
    @Bindable var model: MenuBarModel

    static let icon = "square.stack.3d.up"

    var body: some View {
        Button {
            model.isGroupsExpanded.toggle()
        } label: {
            ListRow(accessory: .disclosure(isExpanded: model.isGroupsExpanded)) {
                RowIcon(systemName: Self.icon)
            } title: {
                Text("Proxy Groups", bundle: .module).font(PanelFont.row)
            } value: {
                Text("\(model.groups.count) groups", bundle: .module).monospacedDigit()
            }
        }
        .buttonStyle(PanelRowButtonStyle())
        .accessibilityAddTraits(model.isGroupsExpanded ? .isSelected : [])
        .disabled(!model.isCoreRunning)
        .opacity(model.isCoreRunning ? 1 : 0.55)
    }
}

/// The unfolded groups under 代理组, in the subscription's order, then the relay chain:
/// the part of the middle that scrolls.
struct ProxyGroupList: View {
    let model: MenuBarModel
    let scroll: MiddleScrollState

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.groups) { group in
                GroupRow(model: model, group: group, scroll: scroll)
            }
            ChainRow(model: model)
        }
        .disabled(!model.isCoreRunning)
        .opacity(model.isCoreRunning ? 1 : 0.55)
    }
}

/// The relay chain, a toggle at the end of the groups: the selection mark while traffic
/// leaves through it, the hop it dials through, and its whole delay.
private struct ChainRow: View {
    let model: MenuBarModel

    var body: some View {
        let via = model.pick(of: model.chain.via).path.last ?? model.chain.via
        Button {
            model.isChainActive.toggle()
        } label: {
            ListRow(latency: model.chainLatency) {
                SelectionMark(isOn: model.isChainActive)
            } title: {
                Text(verbatim: model.chain.name)
                    .font(model.isChainActive ? PanelFont.rowEmphasis : PanelFont.row)
                    .truncationMode(.tail)
            } value: {
                Text("via", bundle: .module) + Text(verbatim: " ") + ProxyName.text(via)
            }
        }
        .buttonStyle(PanelRowButtonStyle())
        .accessibilityAddTraits(model.isChainActive ? .isSelected : [])
    }
}

/// A group's row in the unfolded list: no icon, its name verbatim in the label column,
/// its pick and delay on the right, a chevron saying it opens its nodes. While its flyout
/// shows, the row stays highlighted.
struct GroupRow: View {
    let model: MenuBarModel
    let group: ProxyGroup
    let scroll: MiddleScrollState

    var body: some View {
        let summary = GroupSummary(model: model, group: group)
        let detail = MenuBarModel.Detail.group(group.name)
        let isOpen = model.detail == detail
        Button {
            model.toggleDetail(detail, anchor: scroll.anchor(for: detail))
        } label: {
            ListRow(latency: summary.latency, accessory: .chevron) {
                Color.clear.frame(height: 1)
            } title: {
                ProxyName.text(group.name)
                    .font(isOpen ? PanelFont.rowEmphasis : PanelFont.row)
                    .truncationMode(.tail)
            } value: {
                summary.value
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen))
        .accessibilityValue(summary.value)
        .help(Text(verbatim: group.name))
        .reportsListRowTop(detail, to: scroll)
    }
}

/// What a group row shows on its right: the node it ends at, verbatim, with that node's
/// delay; or 跟随 <group> when it points at another group (that group's row carries the
/// delay); or 直连 / 拒绝, which have no delay.
struct GroupSummary {
    let value: Text
    let latency: Latency?

    init(model: MenuBarModel, group: ProxyGroup) {
        let pick = model.pick(of: group.name)
        guard let first = pick.path.first, let last = pick.path.last else {
            value = Text(verbatim: "")
            latency = nil
            return
        }
        if model.isGroup(first) {
            value = Text("Follows \(first)", bundle: .module)
            latency = nil
        } else {
            value = ProxyName.text(last)
            latency = pick.latency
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
