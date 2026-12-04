import Foundation
import SwiftUI

/// The middle's first row, a menu row like the bottom menu's: 订阅, then the current
/// subscription's name and usage, then ›. A badge or a spinner replaces only the usage;
/// the name gives way at its tail first, so the usage or badge always shows whole. It
/// opens the subscription flyout.
struct SubscriptionMenuRow: View {
    let model: MenuBarModel
    let scroll: MiddleScrollState

    static let icon = "link"

    var body: some View {
        if let current = model.currentSubscription {
            Button {
                model.toggleDetail(.subscriptions, anchor: scroll.anchor(for: .subscriptions))
            } label: {
                ListRow(accessory: .chevron, keepsValue: true) {
                    RowIcon(systemName: Self.icon)
                } title: {
                    Text("Subscription", bundle: .module)
                        .font(PanelFont.row)
                        .fixedSize()
                } value: {
                    SubscriptionSummary(subscription: current, badge: model.badge(for: current))
                }
            }
            .buttonStyle(PanelRowButtonStyle(isOpen: model.detail == .subscriptions))
            .reportsRowTop(.subscriptions, to: scroll)
        }
    }
}

/// The subscription row's trailing side: the name verbatim, truncating at its tail, then
/// the usage, or the badge or spinner that replaces it.
struct SubscriptionSummary: View {
    let subscription: Subscription
    let badge: SubscriptionBadge?

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: subscription.name)
                .lineLimit(1)
                .truncationMode(.tail)
            switch badge {
            case .updating:
                SmallSpinner()
            case .some(let badge):
                SubscriptionBadgeView(badge: badge)
            case nil:
                if let usage = subscription.usage {
                    Text(verbatim: "· " + SubscriptionText.usage(usage))
                        .monospacedDigit()
                        .fixedSize()
                }
            }
        }
    }
}

/// A subscription's badge, in the update badge's shape: red when the update failed or the
/// plan has ended, orange when it ends within a week or the traffic is nearly gone.
struct SubscriptionBadgeView: View {
    let badge: SubscriptionBadge

    var body: some View {
        switch badge {
        case .updating:
            SmallSpinner()
        case .failed:
            PanelBadge(text: Text("Update Failed", bundle: .module), tone: .critical)
        case .expired:
            PanelBadge(text: Text("Expired", bundle: .module), tone: .critical)
        case .expiresSoon(let days):
            PanelBadge(text: Text("Expires in \(days) days", bundle: .module), tone: .warning)
        case .lowTraffic(let percentLeft):
            let percent = "\(percentLeft)%"
            PanelBadge(text: Text("\(percent) left", bundle: .module), tone: .warning)
        }
    }
}

/// One subscription in the subscription flyout, two lines in the row grammar's columns:
///
///     ✓ 机场 A                     2 小时前更新
///       1.9 / 60 GB · 12-31 到期
///
/// A click switches to it. Under the pointer, a ↻ replaces the status and updates just
/// this subscription; it sits over the row, so its click never switches.
struct SubscriptionEntry: View {
    let model: MenuBarModel
    let subscription: Subscription
    var isHoveredOverride = false
    @State private var isHovered = false

    var body: some View {
        let isCurrent = subscription.id == model.currentSubscriptionID
        let isUpdating = model.isUpdating(subscription)
        let showsHover = isHovered || isHoveredOverride
        let showsRefresh = showsHover && !isUpdating
        Button {
            model.selectSubscription(subscription.id)
        } label: {
            HStack(alignment: .top, spacing: PanelMetrics.columnSpacing) {
                SelectionMark(isOn: isCurrent)
                    .frame(width: PanelMetrics.iconColumn, height: PanelMetrics.firstLineHeight)
                VStack(alignment: .leading, spacing: PanelMetrics.lineSpacing) {
                    HStack(spacing: 8) {
                        Text(verbatim: subscription.name)
                            .font(PanelFont.row)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if !showsRefresh {
                            status(isUpdating: isUpdating)
                        }
                    }
                    .frame(height: PanelMetrics.firstLineHeight)
                    caption
                        .frame(height: PanelMetrics.captionHeight)
                }
            }
            .padding(.vertical, PanelMetrics.twoLineVerticalPadding)
            .frame(height: PanelMetrics.twoLineRowHeight)
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover))
        .overlay(alignment: .topTrailing) {
            if showsRefresh {
                RowActionButton(systemName: "arrow.clockwise", label: Text("Update", bundle: .module)) {
                    model.updateSubscription(subscription.id)
                }
                .padding(.trailing, PanelMetrics.gutter - RowActionButton.outset)
                .padding(
                    .top,
                    PanelMetrics.twoLineVerticalPadding + (PanelMetrics.firstLineHeight - RowActionButton.size) / 2)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityAction(named: Text("Update", bundle: .module)) {
            model.updateSubscription(subscription.id)
        }
        .help(Text(verbatim: subscription.name))
    }

    /// 2 小时前更新, 更新失败 in red, or 更新中… with a spinner.
    @ViewBuilder private func status(isUpdating: Bool) -> some View {
        Group {
            if isUpdating {
                HStack(spacing: 5) {
                    SmallSpinner()
                    Text("Updating…", bundle: .module)
                }
            } else if subscription.failure != nil {
                Text("Update Failed", bundle: .module)
                    .foregroundStyle(PanelColor.critical)
            } else {
                SubscriptionText.updated(ago: model.now - subscription.updatedAt)
            }
        }
        .font(PanelFont.detail)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
    }

    /// The usage and plan end; or why and when the last update failed.
    @ViewBuilder private var caption: some View {
        Group {
            if let failure = subscription.failure {
                SubscriptionText.reason(failure.reason)
                    + Text(verbatim: " · ")
                    + SubscriptionText.ago(model.now - failure.at)
            } else if let usage = subscription.usage {
                Text(verbatim: SubscriptionText.usage(usage) + " · ")
                    + Text("Expires \(usage.expiryDate)", bundle: .module)
            }
        }
        .font(PanelFont.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// How the panel words a subscription's numbers and times.
enum SubscriptionText {
    /// "1.9 / 60 GB".
    static func usage(_ usage: Subscription.Usage) -> String {
        "\(gigabytes(usage.usedGigabytes)) / \(gigabytes(usage.totalGigabytes)) GB"
    }

    /// "1.9", "60", "56.4": at most one decimal, none when whole.
    static func gigabytes(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }

    /// 2 小时前更新, or 刚刚更新 within the last minute.
    static func updated(ago: Duration) -> Text {
        ago < justNow
            ? Text("Updated just now", bundle: .module)
            : Text("Updated \(relative(ago))", bundle: .module)
    }

    /// 3 小时前, or 刚刚 within the last minute.
    static func ago(_ ago: Duration) -> Text {
        ago < justNow ? Text("Just now", bundle: .module) : Text(verbatim: relative(ago))
    }

    static func reason(_ reason: Subscription.Failure.Reason) -> Text {
        switch reason {
        case .timedOut: Text("Connection timed out", bundle: .module)
        case .httpStatus(let status): Text("HTTP error \(String(status))", bundle: .module)
        }
    }

    private static let justNow: Duration = .seconds(60)

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private static func relative(_ ago: Duration) -> String {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        if relativeFormatter.locale.identifier != language {
            // The app's language, not the Mac's region: the sentence around it is in that language.
            relativeFormatter.locale = Locale(identifier: language)
        }
        return relativeFormatter.localizedString(fromTimeInterval: -Double(ago.components.seconds))
    }
}
