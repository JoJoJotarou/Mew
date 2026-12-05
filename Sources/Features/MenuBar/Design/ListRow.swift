import Platform
import SwiftUI

/// The grammar of the panel's one-line rows: the middle's and the bottom menu's rows,
/// group rows, and a flyout's actions. A flyout's node and subscription rows
/// have their own (`FlyoutRow`). Inside the gutters, left to right:
///
///     | icon 20 | title …        value | latency 46 | accessory 12 |
///
/// The icon column holds a symbol on the panel's menu rows, so their titles start at
/// `titleInset`. A flyout's group rows hold their type's badge there
/// (`GroupTypeBadgeView.size` wide). The accessory column is
/// reserved on every row, so the latency column's trailing edge lines up across them. A
/// row without a delay leaves out the latency column and lets its value run to that same
/// trailing edge.
struct ListRow<Icon: View, Title: View, Value: View>: View {
    var latency: Latency?
    var accessory: RowAccessory = .none
    /// The value never truncates; the title gives way first (a subscription's usage).
    var keepsValue = false
    /// The icon column's width: the subscription flyout's actions take its rail's
    /// (`PanelMetrics.railWidth`), so their titles start where its names do; nil for no
    /// icon column at all.
    var iconWidth: CGFloat? = PanelMetrics.iconColumn
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: PanelMetrics.columnSpacing) {
            if let iconWidth {
                icon
                    .frame(width: iconWidth)
            }
            title
                .lineLimit(1)
                .layoutPriority(keepsValue ? 1 : 2)
            Spacer(minLength: 0)
            value
                .font(PanelFont.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(keepsValue ? 2 : 1)
            if let latency {
                LatencyText(latency: latency)
                    .frame(width: PanelMetrics.latencyColumn, alignment: .trailing)
            }
            accessoryView
                .frame(width: PanelMetrics.accessoryColumn)
        }
        .frame(height: PanelMetrics.rowHeight)
    }

    @ViewBuilder private var accessoryView: some View {
        switch accessory {
        case .none:
            Color.clear.frame(height: 1)
        case .chevron:
            DisclosureChevron()
        }
    }
}

extension ListRow where Icon == EmptyView {
    /// A row with no icon column: its title starts at the gutter.
    init(
        latency: Latency? = nil,
        accessory: RowAccessory = .none,
        @ViewBuilder title: () -> Title,
        @ViewBuilder value: () -> Value
    ) {
        self.init(
            latency: latency, accessory: accessory, iconWidth: nil,
            icon: { EmptyView() }, title: title, value: value)
    }
}

extension ListRow where Value == EmptyView {
    init(
        latency: Latency? = nil,
        accessory: RowAccessory = .none,
        iconWidth: CGFloat? = PanelMetrics.iconColumn,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder title: () -> Title
    ) {
        self.init(
            latency: latency, accessory: accessory, iconWidth: iconWidth, icon: icon, title: title,
            value: { EmptyView() })
    }
}

/// What a row shows in its last column.
enum RowAccessory: Equatable {
    case none
    /// The row opens a flyout.
    case chevron
}

/// "86 ms" or 超时 in the colour its grade has (`Latency.tone`);
/// digits tabular so the column reads cleanly.
struct LatencyText: View {
    let latency: Latency

    /// The delay's words, uncoloured: for accessibility values.
    static func label(_ latency: Latency) -> Text {
        switch latency {
        case .milliseconds(let value): Text(verbatim: "\(value) ms")
        case .timeout: Text("Timeout", bundle: .module)
        }
    }

    var body: some View {
        Self.label(latency)
            .font(PanelFont.latency)
            .foregroundStyle(latency.tone.color)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A flyout's two-line row: a node, a subscription. Both lines run from the gutter; the
/// status area ends at the trailing gutter, centred on the whole row:
///
///     🇭🇰【亚洲】香港01丨直连
///     Trojan · UDP                              45 ms
///
/// (the delay sits halfway between the lines). The status never truncates; the lines give
/// way. A row with nothing to show there passes an `EmptyView` and its lines run to the
/// trailing gutter. The current node says so with its highlight
/// (`PanelRowButtonStyle.isSelected`), not with a mark; the subscription entry puts its
/// usage ring before the row and marks the current one with a check (`SubscriptionEntry`).
struct FlyoutRow<Title: View, Caption: View, Status: View>: View {
    @ViewBuilder let title: Title
    @ViewBuilder let caption: Caption
    @ViewBuilder let status: Status

    var body: some View {
        HStack(spacing: PanelMetrics.columnSpacing) {
            VStack(alignment: .leading, spacing: PanelMetrics.lineSpacing) {
                title
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .frame(height: PanelMetrics.firstLineHeight)
                caption
                    .font(PanelFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .frame(height: PanelMetrics.captionHeight)
            }
            status
        }
        .padding(.vertical, PanelMetrics.twoLineVerticalPadding)
        .frame(height: PanelMetrics.twoLineRowHeight)
    }
}

extension RowActionButton {
    /// The room a status button (the bolt, the ↻) covers at the end of a flyout row's
    /// status area: the glyph, without the wash's outset. A status keeps at least this
    /// much, so the button never covers anything else in it.
    static var statusWidth: CGFloat { size - outset }
}

extension View {
    /// Places a `RowActionButton` in an overlay of a flyout row, over the end of its
    /// status area at the trailing gutter: centred on the whole row (a node's bolt, in a
    /// `.trailing` overlay) or on the first line (a subscription's ↻, in a `.topTrailing`
    /// one). It sits over the row, not in it, so its click never reaches the row's own
    /// button.
    func placedAsFlyoutStatusButton(onFirstLine: Bool = false) -> some View {
        self
            .padding(.trailing, PanelMetrics.gutter - RowActionButton.outset)
            .padding(
                .top,
                onFirstLine
                    ? PanelMetrics.twoLineVerticalPadding + (PanelMetrics.firstLineHeight - RowActionButton.size) / 2
                    : 0
            )
    }
}
