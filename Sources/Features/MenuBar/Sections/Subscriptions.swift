import Foundation
import Platform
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

/// One subscription in the subscription flyout: its usage ring in the flyout's rail, then
/// a flyout's row (`FlyoutRow`):
///
///      ╭─╮   机场 A                                        ✓
///      ╰─╯   38.2 / 200 GB · Expires 12-31       3 minutes ago
///
/// The ring spans both lines, centred on the row, in a rail as wide on every entry (and
/// under the flyout's actions' symbols), so names and quotas start at one x. A provider
/// that sends no usage gets a dotted track in its place. The first line is the name; at
/// its end a spinner while it updates, or under the pointer a ↻ that updates just this
/// subscription (it sits over the row, so its click never switches). The second line:
/// the quota, then the plan's end, or "No usage info"; at its end when it last updated,
/// or "Update failed" in red with the reason in its tooltip. No badges: a plan near or
/// past its end colours its date, little traffic left colours the ring (orange, red).
///
/// The current subscription has no highlight. It is marked by an accent check
/// (`SubscriptionCheck`) at the first line's end where the ↻ shows, the ↻ taking its place
/// under the pointer and the spinner while it updates. Its name keeps the row's weight, as
/// a menu's checked item does. A click switches to it; the pointer still on the row, the
/// check stays instead of the ↻ until the pointer leaves, so the switch shows at once.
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
    /// Set by the click that switches to this row; cleared when the pointer leaves it.
    @State private var heldSinceSelect = false

    static let updateIcon = "arrow.clockwise"

    /// What the first line's trailing spot shows.
    enum Trailing: Equatable {
        case spinner, check, update, none
    }

    /// The spinner wins; then the check of a current row not hovered, or one just switched
    /// to and still under the pointer; then the ↻ under the pointer.
    static func trailing(isCurrent: Bool, isHovered: Bool, isUpdating: Bool, heldSinceSelect: Bool) -> Trailing {
        if isUpdating { return .spinner }
        if isCurrent && (!isHovered || heldSinceSelect) { return .check }
        return isHovered ? .update : .none
    }

    static func == (lhs: SubscriptionEntry, rhs: SubscriptionEntry) -> Bool {
        lhs.subscription == rhs.subscription && lhs.isCurrent == rhs.isCurrent
            && lhs.isUpdating == rhs.isUpdating && lhs.expiryAlert == rhs.expiryAlert && lhs.ago == rhs.ago
            && lhs.isHoveredOverride == rhs.isHoveredOverride
    }

    var body: some View {
        let showsHover = isHovered || isHoveredOverride
        let trailing = Self.trailing(
            isCurrent: isCurrent, isHovered: showsHover, isUpdating: isUpdating, heldSinceSelect: heldSinceSelect)
        Button {
            if !isCurrent { heldSinceSelect = true }
            actions.select(subscription.id)
        } label: {
            HStack(spacing: PanelMetrics.columnSpacing) {
                UsageRing(fractionUsed: subscription.usage?.fractionUsed, alert: subscription.usage?.trafficAlert)
                    .frame(width: PanelMetrics.railWidth)
                FlyoutRow {
                    HStack(spacing: PanelMetrics.columnSpacing) {
                        Text(verbatim: subscription.name)
                            .font(PanelFont.row)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // The ↻'s room, kept so the name never runs under it.
                        ZStack(alignment: .trailing) {
                            switch trailing {
                            case .spinner: SmallSpinner()
                            case .check: SubscriptionCheck()
                            case .update, .none: EmptyView()
                            }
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
        }
        .buttonStyle(PanelRowButtonStyle(isHovered: showsHover))
        .overlay(alignment: .topTrailing) {
            if trailing == .update {
                RowActionButton(systemName: Self.updateIcon, label: Text("Update", bundle: .module)) {
                    actions.update(subscription.id)
                }
                .placedAsFlyoutStatusButton(onFirstLine: true)
            }
        }
        .onHover {
            isHovered = $0
            if !$0 { heldSinceSelect = false }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityAction(named: Text("Update", bundle: .module)) {
            actions.update(subscription.id)
        }
        .help(Text(verbatim: subscription.name))
    }

    /// The quota and the plan's end; when the provider sends no usage, the words saying so.
    @ViewBuilder private var usage: some View {
        if let usage = subscription.usage {
            (Text(verbatim: SubscriptionText.usage(usage) + " · ") + expiry(usage))
                .lineLimit(1)
                .truncationMode(.tail)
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

/// A donut of the share of a plan's traffic used, centred in the subscription flyout's rail
/// and as large as the actions' symbols below it:
/// a grey track, the used share in the secondary colour, orange or red when little or none
/// is left. With no usage from the provider, a dotted track keeps the rail's place without
/// reading as an empty plan.
struct UsageRing: View {
    let fractionUsed: Double?
    var alert: SubscriptionAlert?

    static let diameter: CGFloat = 16
    /// Where the ring's ink starts, from its row's leading edge: centred in the rail.
    static let leadingInk = PanelMetrics.gutter + (PanelMetrics.railWidth - diameter) / 2
    static let lineWidth: CGFloat = 2.5
    /// The dotted track: dots this wide, a whole number of them around the ring.
    private static let dotWidth: CGFloat = 1.5
    private static let dotCount: CGFloat = 14

    var body: some View {
        ZStack {
            if let fractionUsed {
                Circle()
                    .stroke(PanelColor.fillStrong, lineWidth: Self.lineWidth)
                Circle()
                    .trim(from: 0, to: min(max(fractionUsed, 0), 1))
                    .stroke(
                        alert?.color ?? Color.secondary, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
            } else {
                let circumference = .pi * (Self.diameter - Self.lineWidth)
                Circle()
                    .stroke(
                        PanelColor.fillStrong,
                        style: StrokeStyle(
                            lineWidth: Self.dotWidth, lineCap: .round, dash: [0, circumference / Self.dotCount]))
            }
        }
        .padding(Self.lineWidth / 2)
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }
}

/// The current subscription's check: a thin drawn stroke with round ends in the system
/// accent colour, in the ↻'s room at the end of the first line. It draws 2pt smaller than
/// that room, as it read too large beside the name at the ↻'s size.
struct SubscriptionCheck: View {
    static let side = RowActionButton.statusWidth - 2

    var body: some View {
        CheckShape()
            .stroke(
                Color.accentColor,
                style: StrokeStyle(lineWidth: max(1.3, Self.side * 0.1), lineCap: .round, lineJoin: .round)
            )
            .frame(width: Self.side * 0.72, height: Self.side * 0.56)
            .frame(width: Self.side, height: Self.side)
            .accessibilityHidden(true)
    }
}

/// A check's two strokes across its rect: a short one down to the bottom, a long one up.
private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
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
