import DesignSystem
import SwiftUI

/// 16x16 square badge displaying a proxy group's strategy letter (`S`/`U`/`F`/`L`).
/// Inverts when the group has a pinned member (`fixed != nil`).
struct GroupTypeBadge: View {
    let kind: ProxyGroupKind
    let isPinned: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.badge, style: .continuous)
        Text(verbatim: kind.badgeLetter)
            .font(Typography.smallMark)
            .foregroundStyle(
                isPinned
                    ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                    : AnyShapeStyle(.secondary)
            )
            .frame(width: Metrics.badgeSize, height: Metrics.badgeSize)
            .background {
                shape.fill(
                    isPinned
                        ? AnyShapeStyle(.primary)
                        : AnyShapeStyle(Color(nsColor: .secondarySystemFill))
                )
            }
            .help(Text(verbatim: kind.mihomoType))
            .accessibilityHidden(true)
    }
}

/// Right-aligned 46 pt delay cell displaying graded milliseconds, "Timeout", or "—".
struct ProxyDelayView: View {
    let latency: ProxyLatency?

    var body: some View {
        Group {
            if let latency {
                latency.label
                    .foregroundStyle(Color(nsColor: latency.nsColor))
            } else {
                Text(verbatim: "—")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(Typography.delay)
        .lineLimit(1)
        .fixedSize()
        .frame(width: Metrics.delayColumn, alignment: .trailing)
    }
}

/// 3 x 14 pt vertical accent bar indicating the currently selected node inside a row's highlight.
struct FlyoutSelectionBar: View {
    static let barWidth: CGFloat = 3
    static let barHeight: CGFloat = 14

    private var leadingPadding: CGFloat {
        (Metrics.rowHighlightInset + Metrics.gutter - Self.barWidth) / 2
    }

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor)
            .frame(width: Self.barWidth, height: Self.barHeight)
            .padding(.leading, leadingPadding)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Custom drawn A/Z + down-arrow glyph so CJK locales do not substitute CJK characters.
struct AlphabeticalSortGlyph: View {
    var body: some View {
        HStack(spacing: 1) {
            VStack(spacing: -1.5) {
                Text(verbatim: "A")
                Text(verbatim: "Z")
            }
            .font(.system(size: 7, weight: .bold))
            Image(systemName: "arrow.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .fixedSize()
    }
}
