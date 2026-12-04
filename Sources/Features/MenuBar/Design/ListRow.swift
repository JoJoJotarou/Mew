import SwiftUI

/// The grammar of the panel's one-line rows: the middle's and the bottom menu's rows,
/// group and chain rows, and a flyout's actions. A flyout's node and subscription rows
/// have their own (`FlyoutRow`). Inside the gutters, left to right:
///
///     | icon 20 | title …        value | latency 46 | accessory 12 |
///
/// The icon column is reserved on every row: a symbol on menu rows, the selection mark on
/// rows that pick, empty on group rows. So every title starts at `titleInset`. The accessory column is reserved too, so the latency column's
/// trailing edge lines up across all rows. A row without a delay leaves out the latency
/// column and lets its value run to that same trailing edge.
struct ListRow<Icon: View, Title: View, Value: View>: View {
    var latency: Latency?
    var accessory: RowAccessory = .none
    /// The value never truncates; the title gives way first (a subscription's usage).
    var keepsValue = false
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: PanelMetrics.columnSpacing) {
            icon
                .frame(width: PanelMetrics.iconColumn)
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
        case .disclosure(let isExpanded):
            DisclosureChevron(direction: isExpanded ? .up : .down)
        }
    }
}

extension ListRow where Value == EmptyView {
    init(
        latency: Latency? = nil,
        accessory: RowAccessory = .none,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder title: () -> Title
    ) {
        self.init(
            latency: latency, accessory: accessory, icon: icon, title: title,
            value: { EmptyView() })
    }
}

/// What a row shows in its last column.
enum RowAccessory: Equatable {
    case none
    /// The row opens a flyout.
    case chevron
    /// The row unfolds a list under itself: down while folded, up while unfolded.
    case disclosure(isExpanded: Bool)
}

/// "86 ms" in its tone's color, or 超时 in grey; digits tabular so the column reads cleanly.
struct LatencyText: View {
    let latency: Latency

    var body: some View {
        Group {
            switch latency {
            case .milliseconds(let value): Text(verbatim: "\(value) ms")
            case .timeout: Text("Timeout", bundle: .module)
            }
        }
        .font(PanelFont.latency)
        .foregroundStyle(latency.tone.color)
        .lineLimit(1)
        .fixedSize()
    }
}

/// The current pick in the main panel (the relay chain's row), like a macOS menu's
/// checkmark: in the icon column, in the label color (never the system accent), as heavy
/// as the row's text; or the empty column it would take. Flyout rows use `SelectionIcon`.
struct SelectionMark: View {
    let isOn: Bool

    var body: some View {
        if isOn {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

/// A flyout's two-line row: a node, a subscription. The content runs from the gutter;
/// the status area ends at the trailing gutter, centred on the first line, and the caption
/// runs under both:
///
///     🇭🇰【亚洲】香港01丨直连                 45 ms ⓥ
///     Trojan · UDP
///
/// The status area ends in the selection slot: the current pick's `SelectionIcon`, or the
/// empty room it would take, so whatever sits before it lines up across rows. The status
/// never truncates; the title gives way.
struct FlyoutRow<Title: View, Caption: View, Status: View>: View {
    let isSelected: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let caption: Caption
    @ViewBuilder let status: Status

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.lineSpacing) {
            HStack(spacing: PanelMetrics.columnSpacing) {
                title
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                HStack(spacing: PanelMetrics.statusSpacing) {
                    status
                    SelectionIcon(isOn: isSelected)
                }
            }
            .frame(height: PanelMetrics.firstLineHeight)
            caption
                .font(PanelFont.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .frame(height: PanelMetrics.captionHeight)
        }
        .padding(.vertical, PanelMetrics.twoLineVerticalPadding)
        .frame(height: PanelMetrics.twoLineRowHeight)
    }
}

extension RowActionButton {
    /// The room a status button (the bolt, the ↻) covers at a flyout row's status area's
    /// end, before the selection slot: the glyph, without the wash's outset. A status keeps
    /// at least this much, so the button never covers anything else in it.
    static var statusWidth: CGFloat { size - outset }
}

extension View {
    /// Places a `RowActionButton` in a `.topTrailing` overlay of a flyout row: over the
    /// status area's end, before the selection slot, centred on the first line. It sits
    /// over the row, not in it, so its click never reaches the row's own button.
    func placedAsFlyoutStatusButton() -> some View {
        self
            .padding(
                .trailing,
                PanelMetrics.gutter + PanelMetrics.selectionColumn + PanelMetrics.statusSpacing
                    - RowActionButton.outset
            )
            .padding(
                .top, PanelMetrics.twoLineVerticalPadding + (PanelMetrics.firstLineHeight - RowActionButton.size) / 2)
    }
}

/// The current pick in a flyout row's selection slot: a filled check circle in the system
/// accent; the empty slot on every other row.
struct SelectionIcon: View {
    let isOn: Bool

    static let systemName = "checkmark.circle.fill"

    var body: some View {
        ZStack {
            if isOn {
                Image(systemName: Self.systemName)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                    // The row says it is selected with its `isSelected` trait.
                    .accessibilityHidden(true)
            }
        }
        .frame(width: PanelMetrics.selectionColumn, height: PanelMetrics.firstLineHeight)
    }
}
