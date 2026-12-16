import AppKitBridge
import DesignSystem
import Profiles
import SwiftUI

/// Exact height layout for the Subscriptions flyout so `FlyoutPlacement` and `ScrollView`
/// cap cleanly to whole 44 pt subscription rows above the inset divider and 28 pt action rows.
struct SubscriptionsFlyoutLayout {
    static let railWidth: CGFloat = 22
    static let topPadding: CGFloat = PanelMetrics.flyoutFirstRowTop
    static let scrollBottomPadding: CGFloat = 4
    static let dividerHeight: CGFloat = 1
    static let actionTopPadding: CGFloat = 4
    static let actionCount: Int = 3
    static let bottomPadding: CGFloat = Metrics.sectionSpacing
    static let tailHeight: CGFloat =
        dividerHeight + actionTopPadding + CGFloat(actionCount) * Metrics.rowHeight + bottomPadding

    let subscriptionCount: Int

    var fullHeight: CGFloat {
        let rowsHeight = CGFloat(max(subscriptionCount, 1)) * Metrics.twoLineRowHeight
        return Self.topPadding + rowsHeight + Self.scrollBottomPadding + Self.tailHeight
    }

    func height(cappedAt maxHeight: CGFloat) -> CGFloat {
        let full = fullHeight
        guard full > maxHeight else { return full }
        let room = maxHeight - Self.topPadding - Self.tailHeight
        let visibleRows = max(1, Int((room / Metrics.twoLineRowHeight).rounded(.down)))
        return Self.topPadding + CGFloat(visibleRows) * Metrics.twoLineRowHeight + Self.tailHeight
    }
}

/// Second-level flyout showing every subscription with a usage ring, status/actions, and a
/// bottom action section (`Update All`, `Import from Clipboard`, `Manage Subscriptions…`).
struct SubscriptionFlyoutView: View {
    let model: MenuBarModel
    let maxHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let subscriptions = model.subscriptions
        let layout = SubscriptionsFlyoutLayout(subscriptionCount: subscriptions.count)
        let cappedHeight = layout.height(cappedAt: maxHeight)
        let currentID = model.activeSubscriptionID
        let updatingIDs = model.updatingSubscriptionIDs
        let now = model.now

        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if subscriptions.isEmpty {
                            emptyRow
                        } else {
                            ForEach(subscriptions) { subscription in
                                let rowID = PanelRowID.subscriptionItem(subscription.id)
                                let isFocused =
                                    model.keyboard.isFlyoutOpen && model.keyboard.flyoutFocusedRowID == rowID
                                SubscriptionEntry(
                                    subscription: subscription,
                                    isCurrent: subscription.id == currentID,
                                    isUpdating: updatingIDs.contains(subscription.id),
                                    isKeyboardFocused: isFocused,
                                    now: now,
                                    onSelect: { model.selectSubscription(subscription.id) },
                                    onUpdate: { model.updateSubscription(subscription.id) }
                                )
                                .id(subscription.id)
                            }
                        }
                    }
                    .padding(.top, SubscriptionsFlyoutLayout.topPadding)
                    .padding(.bottom, SubscriptionsFlyoutLayout.scrollBottomPadding)
                    .scrollBarWithoutTrack()
                }
                .onChange(of: subscriptions.map(\.id)) { oldIDs, newIDs in
                    if oldIDs.count != newIDs.count {
                        model.notifySubscriptionsFlyoutLayoutChanged()
                    }
                    let oldSet = Set(oldIDs)
                    if let addedID = newIDs.last(where: { !oldSet.contains($0) }) {
                        if reduceMotion {
                            proxy.scrollTo(addedID, anchor: .bottom)
                        } else {
                            withAnimation(Motion.expand) {
                                proxy.scrollTo(addedID, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            Hairline()

            VStack(spacing: 0) {
                actionRow(
                    id: PanelRowID.subscriptionUpdateAll,
                    icon: "arrow.clockwise",
                    title: Text("Update All", bundle: .module),
                    isBusy: model.isUpdatingAllSubscriptions,
                    tooltip: Text("Download the latest profiles for all subscriptions", bundle: .module)
                ) {
                    model.updateAllSubscriptions()
                }
                .disabled(model.isUpdatingAllSubscriptions || subscriptions.isEmpty)

                importFromClipboardRow

                actionRow(
                    id: PanelRowID.subscriptionManage,
                    icon: "list.bullet",
                    title: Text("Manage Subscriptions…", bundle: .module),
                    tooltip: Text("Open Subscriptions in the main window", bundle: .module)
                ) {
                    model.requestOpenMainWindow()
                }
            }
            .padding(.top, SubscriptionsFlyoutLayout.actionTopPadding)
            .padding(.bottom, SubscriptionsFlyoutLayout.bottomPadding)
        }
        .frame(width: Metrics.flyoutWidth, height: cappedHeight, alignment: .top)
    }

    private var emptyRow: some View {
        HStack(spacing: Metrics.columnSpacing) {
            UsageRing(fractionUsed: nil)
                .frame(width: SubscriptionsFlyoutLayout.railWidth)
            Text("No Subscriptions", bundle: .module)
                .font(Typography.row)
                .foregroundStyle(.tertiary)
            Spacer(minLength: Metrics.columnSpacing)
        }
        .padding(.horizontal, Metrics.gutter)
        .frame(height: Metrics.twoLineRowHeight)
    }

    private var importFromClipboardRow: some View {
        let isFocused =
            model.keyboard.isFlyoutOpen
            && model.keyboard.flyoutFocusedRowID == PanelRowID.subscriptionImportClipboard
        let error = model.clipboardImportError

        return Button {
            model.importSubscriptionFromClipboard()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                if model.isImportingFromClipboard {
                    SmallSpinner()
                        .frame(width: SubscriptionsFlyoutLayout.railWidth, alignment: .center)
                } else {
                    RowIcon(systemName: "plus", columnWidth: SubscriptionsFlyoutLayout.railWidth)
                }
                Text("Import from Clipboard", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: Metrics.columnSpacing)
                if let error {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(Typography.smallMark)
                        Text(verbatim: error)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Color(nsColor: Palette.critical))
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .disabled(model.isImportingFromClipboard)
        .help(
            error.map { Text(verbatim: $0) }
                ?? Text("Import a subscription URL from the clipboard", bundle: .module)
        )
    }

    private func actionRow(
        id: String,
        icon: String,
        title: Text,
        isBusy: Bool = false,
        tooltip: Text,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = model.keyboard.isFlyoutOpen && model.keyboard.flyoutFocusedRowID == id
        return Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                if isBusy {
                    SmallSpinner()
                        .frame(width: SubscriptionsFlyoutLayout.railWidth, alignment: .center)
                } else {
                    RowIcon(systemName: icon, columnWidth: SubscriptionsFlyoutLayout.railWidth)
                }
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .help(tooltip)
    }
}

/// Two-line subscription row in the flyout: 16 pt `UsageRing` in a 22 pt rail, line 1 name +
/// spinner/check/update button, line 2 quota + expiry alert + relative last-updated time or
/// `"Update failed"` in `.critical`.
struct SubscriptionEntry: View {
    let subscription: Subscription
    let isCurrent: Bool
    let isUpdating: Bool
    let isKeyboardFocused: Bool
    let now: Date
    let onSelect: () -> Void
    let onUpdate: () -> Void

    @State private var isHovered = false
    /// Preserves the accent checkmark after clicking to switch until the pointer leaves.
    @State private var heldSinceSelect = false

    private static let buttonOutset: CGFloat = 4
    private static let trailingSlotWidth: CGFloat = Metrics.iconButton - buttonOutset
    private static let twoLineVerticalPadding: CGFloat =
        (Metrics.twoLineRowHeight - Metrics.firstLineHeight - Metrics.lineSpacing - Metrics.captionHeight) / 2

    enum Trailing: Equatable {
        case spinner
        case check
        case update
        case none
    }

    static func trailing(
        isCurrent: Bool,
        isHovered: Bool,
        isKeyboardFocused: Bool,
        isUpdating: Bool,
        heldSinceSelect: Bool
    ) -> Trailing {
        if isUpdating { return .spinner }
        if isCurrent && ((!isHovered && !isKeyboardFocused) || (heldSinceSelect && isHovered)) {
            return .check
        }
        return (isHovered || isKeyboardFocused) ? .update : .none
    }

    var body: some View {
        let trailingState = Self.trailing(
            isCurrent: isCurrent,
            isHovered: isHovered,
            isKeyboardFocused: isKeyboardFocused,
            isUpdating: isUpdating,
            heldSinceSelect: heldSinceSelect
        )

        ZStack(alignment: .topTrailing) {
            Button {
                if !isCurrent, isHovered { heldSinceSelect = true }
                onSelect()
            } label: {
                HStack(spacing: Metrics.columnSpacing) {
                    UsageRing(
                        fractionUsed: subscription.usage.flatMap(SubscriptionFormatting.fractionUsed),
                        alert: subscription.usage.flatMap(SubscriptionFormatting.trafficAlert)
                    )
                    .frame(width: SubscriptionsFlyoutLayout.railWidth)

                    VStack(alignment: .leading, spacing: Metrics.lineSpacing) {
                        HStack(spacing: Metrics.columnSpacing) {
                            Text(verbatim: subscription.name)
                                .font(Typography.row)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                            ZStack(alignment: .trailing) {
                                switch trailingState {
                                case .spinner:
                                    SmallSpinner()
                                case .check:
                                    SubscriptionCheck()
                                case .update, .none:
                                    EmptyView()
                                }
                            }
                            .frame(width: Self.trailingSlotWidth, alignment: .trailing)
                        }
                        .frame(height: Metrics.firstLineHeight)

                        HStack(spacing: 10) {
                            usageLine
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            lastUpdateLine
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(height: Metrics.captionHeight)
                    }
                }
            }
            .buttonStyle(
                PanelRowButtonStyle(
                    isFocused: isKeyboardFocused,
                    isHovered: isHovered,
                    rowHeight: Metrics.twoLineRowHeight
                )
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: subscription.name))
            .accessibilityValue(
                Text(
                    verbatim: SubscriptionFormatting.accessibilityValue(
                        for: subscription, isUpdating: isUpdating, now: now))
            )
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityAction(named: Text("Update", bundle: .module)) {
                onUpdate()
            }
            .help(Text(verbatim: rowTooltip))

            if trailingState == .update {
                PanelIconButton(
                    systemName: "arrow.clockwise",
                    label: Text("Update", bundle: .module),
                    tooltip: Text("Download the latest configuration for this subscription", bundle: .module),
                    action: onUpdate
                )
                .padding(.trailing, Metrics.gutter - Self.buttonOutset)
                .padding(.top, Self.twoLineVerticalPadding + (Metrics.firstLineHeight - Metrics.iconButton) / 2)
                .accessibilityHidden(true)
            }
        }
        .frame(width: Metrics.flyoutWidth, height: Metrics.twoLineRowHeight)
        .onHover { hovering in
            isHovered = hovering
            if !hovering { heldSinceSelect = false }
        }
        .onChange(of: isCurrent) { _, current in
            if !current { heldSinceSelect = false }
        }
    }

    @ViewBuilder
    private var usageLine: some View {
        let quota = subscription.usage.flatMap(SubscriptionFormatting.quotaText)
        let expire = subscription.usage?.expire
        if quota == nil, expire == nil {
            Text("No usage info", bundle: .module)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        } else {
            HStack(spacing: 0) {
                if let quota {
                    Text(verbatim: quota + " · ")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let expire {
                    let alert = SubscriptionFormatting.expiryAlert(expire, now: now)
                    let dateString = SubscriptionFormatting.expiryDateText(expire)
                    expiryText(dateString: dateString, alert: alert)
                        .foregroundStyle(alert?.color ?? .secondary)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text("No expiry", bundle: .module)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }

    private func expiryText(dateString: String, alert: SubscriptionAlert?) -> Text {
        if alert == .critical {
            Text("Expired \(dateString)", bundle: .module)
        } else {
            Text("Expires \(dateString)", bundle: .module)
        }
    }

    private var rowTooltip: String {
        let details = SubscriptionFormatting.accessibilityValue(
            for: subscription,
            isUpdating: isUpdating,
            now: now
        )
        return "\(subscription.name)\n\(details)"
    }

    @ViewBuilder
    private var lastUpdateLine: some View {
        if let failure = subscription.lastFailure {
            let reason = SubscriptionFormatting.failureReasonString(failure.reason)
            let ago = SubscriptionFormatting.relativeTimeString(since: failure.date, now: now)
            Text("Update failed", bundle: .module)
                .foregroundStyle(Color(nsColor: Palette.critical))
                .help(Text(verbatim: "\(reason) · \(ago)"))
        } else if let lastUpdated = subscription.lastUpdated {
            SubscriptionFormatting.relativeTimeText(since: lastUpdated, now: now)
        } else {
            Text(verbatim: "—")
                .foregroundStyle(.tertiary)
        }
    }
}

/// Thin accent checkmark drawn in line 1's trailing slot for the current subscription.
struct SubscriptionCheck: View {
    static let side: CGFloat = 14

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

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
    }
}
