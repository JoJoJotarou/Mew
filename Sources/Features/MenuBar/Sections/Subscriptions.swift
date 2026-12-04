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

/// The subscription flyout's entries. It reads the model once (its clock ticks every
/// second while the panel is open) and hands each entry plain values, so an entry redraws
/// only when what it shows changes.
struct SubscriptionRows: View {
    let model: MenuBarModel
    var hoveredEntryID: String?

    var body: some View {
        let actions = SubscriptionEntryActions(model: model)
        let now = model.now
        let currentID = model.currentSubscriptionID
        VStack(spacing: 0) {
            ForEach(model.subscriptions) { subscription in
                let since = subscription.failure?.at ?? subscription.updatedAt
                SubscriptionEntry(
                    subscription: subscription,
                    isCurrent: subscription.id == currentID,
                    isUpdating: model.isUpdating(subscription),
                    expiryAlert: subscription.usage?.expiryAlert(now: now),
                    ago: SubscriptionText.Ago(now - since),
                    isHoveredOverride: hoveredEntryID == subscription.id,
                    actions: actions
                )
                .equatable()
                .frame(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
            }
        }
    }
}

/// What a subscription entry's clicks do, by its id.
struct SubscriptionEntryActions {
    let model: MenuBarModel

    func select(_ id: String) { model.selectSubscription(id) }
    func update(_ id: String) { model.updateSubscription(id) }
}

/// One subscription in the subscription flyout, in a flyout's row (`FlyoutRow`):
///
///     机场 A                                         ↻
///     ◔ 38.2 / 200 GB · Expires 12-31        3 minutes ago
///
/// The first line is the name; at its end a spinner while it updates, or under the
/// pointer a ↻ that updates just this subscription (it sits over the row, so its click
/// never switches). The second line: the usage ring and the quota, then the plan's end;
/// or "No usage info" when the provider sends none; at its end when it last updated, or
/// "Update failed" in red with the reason in its tooltip. No badges: a plan near or past
/// its end colours its date, little traffic left colours the ring (orange, red). The
/// current subscription has the accent highlight and its name in the emphasis weight. A
/// click switches to it.
struct SubscriptionEntry: View, Equatable {
    let subscription: Subscription
    let isCurrent: Bool
    var isUpdating = false
    var expiryAlert: SubscriptionAlert?
    /// Since the last update, or since it failed.
    let ago: SubscriptionText.Ago
    var isHoveredOverride = false
    let actions: SubscriptionEntryActions
    @State private var isHovered = false

    static let updateIcon = "arrow.clockwise"

    static func == (lhs: SubscriptionEntry, rhs: SubscriptionEntry) -> Bool {
        lhs.subscription == rhs.subscription && lhs.isCurrent == rhs.isCurrent && lhs.isUpdating == rhs.isUpdating
            && lhs.expiryAlert == rhs.expiryAlert && lhs.ago == rhs.ago
            && lhs.isHoveredOverride == rhs.isHoveredOverride
    }

    var body: some View {
        let showsHover = isHovered || isHoveredOverride
        let showsUpdate = showsHover && !isUpdating
        Button {
            actions.select(subscription.id)
        } label: {
            FlyoutRow {
                HStack(spacing: PanelMetrics.columnSpacing) {
                    Text(verbatim: subscription.name)
                        .font(isCurrent ? PanelFont.rowEmphasis : PanelFont.row)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The ↻'s room, kept so the name never runs under it.
                    ZStack(alignment: .trailing) {
                        if isUpdating { SmallSpinner() }
                    }
                    .frame(width: RowActionButton.statusWidth, alignment: .trailing)
                }
            } caption: {
                HStack(spacing: PanelMetrics.columnSpacing) {
                    usage
                        .frame(maxWidth: .infinity, alignment: .leading)
                    lastUpdate
                        .lineLimit(1)
                        .fixedSize()
                }
                .monospacedDigit()
            } status: {
                EmptyView()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover, isSelected: isCurrent))
        .overlay(alignment: .topTrailing) {
            if showsUpdate {
                RowActionButton(systemName: Self.updateIcon, label: Text("Update", bundle: .module)) {
                    actions.update(subscription.id)
                }
                .placedAsFlyoutStatusButton(onFirstLine: true)
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityAction(named: Text("Update", bundle: .module)) {
            actions.update(subscription.id)
        }
        .help(Text(verbatim: subscription.name))
    }

    /// The ring, the quota and the plan's end; when the provider sends no usage, the
    /// words saying so in the ring's and the quota's place.
    @ViewBuilder private var usage: some View {
        if let usage = subscription.usage {
            HStack(spacing: 5) {
                UsageRing(fractionUsed: usage.fractionUsed, alert: usage.trafficAlert)
                (Text(verbatim: SubscriptionText.usage(usage) + " · ") + expiry(usage))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            Text("No usage info", bundle: .module)
                .foregroundStyle(.tertiary)
        }
    }

    /// "Expires 12-31", or "Expired 12-02" once the plan has ended, in the alert's colour
    /// when the plan is near or past its end.
    private func expiry(_ usage: Subscription.Usage) -> Text {
        let text =
            switch SubscriptionText.Expiry(alert: expiryAlert) {
            case .runs: Text("Expires \(usage.expiryDate)", bundle: .module)
            case .ended: Text("Expired \(usage.expiryDate)", bundle: .module)
            }
        guard let expiryAlert else { return text }
        return text.foregroundStyle(expiryAlert.color)
    }

    /// When it last updated; or that the last update failed, why and when in its tooltip.
    @ViewBuilder private var lastUpdate: some View {
        if let failure = subscription.failure {
            Text("Update failed", bundle: .module)
                .foregroundStyle(PanelColor.critical)
                .help(SubscriptionText.reason(failure.reason) + Text(verbatim: " · ") + SubscriptionText.ago(ago))
        } else {
            SubscriptionText.ago(ago)
        }
    }
}

/// A small donut of the share of a plan's traffic used, in the row's grey; orange or red
/// when little or none is left. The quota beside it says the numbers.
struct UsageRing: View {
    let fractionUsed: Double
    var alert: SubscriptionAlert?

    static let diameter: CGFloat = 11
    static let lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle()
                .stroke(PanelColor.fillStrong, lineWidth: Self.lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fractionUsed, 0), 1))
                .stroke(alert?.color ?? Color.secondary, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt))
                .rotationEffect(.degrees(-90))
        }
        .padding(Self.lineWidth / 2)
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }
}

/// How the panel words a subscription's numbers and times.
enum SubscriptionText {
    /// The words that end a plan's second line: "Expires 12-31" while it runs, "Expired
    /// 12-02" once it has ended. Both stay in the alert's colour.
    enum Expiry: Equatable {
        case runs
        case ended

        init(alert: SubscriptionAlert?) {
            self = alert == .critical ? .ended : .runs
        }
    }

    /// "1.9 / 60 GB".
    static func usage(_ usage: Subscription.Usage) -> String {
        "\(gigabytes(usage.usedGigabytes)) / \(gigabytes(usage.totalGigabytes)) GB"
    }

    /// "1.9", "60", "56.4": at most one decimal, none when whole.
    static func gigabytes(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }

    /// How long ago something happened, as the panel words it: worked out once per clock
    /// tick by the list, so an entry compares equal while the words stay the same.
    enum Ago: Equatable {
        /// Within the last minute.
        case justNow
        /// "3 hours ago" in the app's language.
        case relative(String)

        init(_ ago: Duration) {
            self = ago < SubscriptionText.justNow ? .justNow : .relative(SubscriptionText.relative(ago))
        }
    }

    /// 3 小时前, or 刚刚 within the last minute.
    static func ago(_ ago: Ago) -> Text {
        switch ago {
        case .justNow: Text("Just now", bundle: .module)
        case .relative(let relative): Text(verbatim: relative)
        }
    }

    static func reason(_ reason: Subscription.Failure.Reason) -> Text {
        switch reason {
        case .timedOut: Text("Connection timed out", bundle: .module)
        case .httpStatus(let status): Text("HTTP error \(String(status))", bundle: .module)
        }
    }

    fileprivate static let justNow: Duration = .seconds(60)

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    fileprivate static func relative(_ ago: Duration) -> String {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        if relativeFormatter.locale.identifier != language {
            // The app's language, not the Mac's region: the sentence around it is in that language.
            relativeFormatter.locale = Locale(identifier: language)
        }
        return relativeFormatter.localizedString(fromTimeInterval: -Double(ago.components.seconds))
    }
}
