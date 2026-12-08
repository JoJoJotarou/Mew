import DesignSystem
import Profiles
import SwiftUI

/// The main panel's Subscription section: shows the active subscription's name and status
/// (or usage), or an empty-state prompt with direct "Add Subscription…" / clipboard import.
struct SubscriptionRow: View {
    let model: MenuBarModel

    var body: some View {
        if let loadError = model.subscriptionsLoadError {
            loadErrorRow(message: loadError)
        } else if model.subscriptions.isEmpty {
            emptyStateRows
        } else {
            activeSubscriptionRow
        }
    }

    private func loadErrorRow(message: String) -> some View {
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.subscriptions
        return Button {
            model.requestOpenMainWindow()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "link")
                Text("Subscription", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .fixedSize()
                Spacer(minLength: Metrics.columnSpacing)
                PanelBadge(text: Text("Load Failed", bundle: .module), tone: .critical)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .accessibilityValue(Text(verbatim: message))
        .accessibilityHint(Text("Open Subscriptions in the main window", bundle: .module))
        .help(Text(verbatim: message))
    }

    private var activeSubscriptionRow: some View {
        let isOpen = model.activeFlyout?.kind == .subscriptions
        let isFocused = !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.subscriptions
        let current = model.activeSubscription
        let isUpdating = current.map { model.updatingSubscriptionIDs.contains($0.id) } ?? false
        let badge = current.flatMap {
            SubscriptionFormatting.badge(for: $0, isUpdating: isUpdating, now: model.now)
        }

        return Button {
            model.toggleFlyout(.subscriptions, anchorOffset: model.rowAnchor(for: PanelRowID.subscriptions))
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "link")
                Text("Subscription", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .layoutPriority(2)
                Spacer(minLength: Metrics.columnSpacing)
                if let current {
                    SubscriptionSummary(subscription: current, badge: badge)
                        .layoutPriority(1)
                } else {
                    Text(verbatim: "—")
                        .font(Typography.detail)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen, isFocused: isFocused))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(PanelRowID.subscriptions, topOffset: minY)
        }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(activeAccessibilityValue(current: current, isOpen: isOpen, isUpdating: isUpdating))
        .accessibilityHint(Text("Opens subscriptions list", bundle: .module))
    }

    @ViewBuilder
    private var emptyStateRows: some View {
        let isAddFocused =
            !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.subscriptions
        Button {
            model.requestOpenMainWindow()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "link")
                Text("No Subscriptions", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer(minLength: Metrics.columnSpacing)
                Text("Add Subscription…", bundle: .module)
                    .font(Typography.detail)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isAddFocused))
        .accessibilityHint(Text("Open Subscriptions in the main window", bundle: .module))
        .help(Text("Open Subscriptions to add a subscription URL", bundle: .module))

        if let clipboardURL = model.clipboardSubscriptionURL {
            emptyClipboardImportRow(url: clipboardURL)
        } else if let error = model.clipboardImportError {
            emptyImportErrorRow(error: error)
        }
    }

    private func emptyClipboardImportRow(url: URL) -> some View {
        let isFocused =
            !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.subscriptionEmptyImport
        return Button {
            model.importSubscriptionFromClipboard()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "plus")
                Text("Import from Clipboard", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .fixedSize()
                Spacer(minLength: Metrics.columnSpacing)
                if model.isImportingFromClipboard {
                    SmallSpinner()
                } else if let error = model.clipboardImportError {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(Typography.smallMark)
                        Text(verbatim: error)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Color(nsColor: Palette.critical))
                } else if let host = url.host() {
                    Text(verbatim: host)
                        .font(Typography.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .disabled(model.isImportingFromClipboard)
        .accessibilityHint(Text("Imports the subscription URL from the clipboard", bundle: .module))
        .help(Text(verbatim: model.clipboardImportError ?? url.absoluteString))
    }

    private func emptyImportErrorRow(error: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Typography.smallMark)
            Text(verbatim: error)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(Typography.caption)
        .foregroundStyle(Color(nsColor: Palette.critical))
        .padding(.horizontal, Metrics.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Metrics.captionHeight + 4)
        .help(Text(verbatim: error))
    }

    private func activeAccessibilityValue(current: Subscription?, isOpen: Bool, isUpdating: Bool) -> Text {
        guard let current else {
            return isOpen ? Text("Expanded", bundle: .module) : Text(verbatim: "—")
        }
        let summary = SubscriptionFormatting.accessibilityValue(for: current, isUpdating: isUpdating, now: model.now)
        let base = Text(verbatim: "\(current.name), \(summary)")
        if isOpen {
            return base + Text(verbatim: ", ") + Text("Expanded", bundle: .module)
        }
        return base
    }
}

/// Trailing summary for the main panel's active subscription row: name verbatim (truncates at
/// tail first), then spinner / status badge / `· <used> / <total>`.
struct SubscriptionSummary: View {
    let subscription: Subscription
    let badge: SubscriptionBadge?

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: subscription.name)
                .font(Typography.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)

            Group {
                switch badge {
                case .updating:
                    SmallSpinner()
                case .some(let badge):
                    SubscriptionBadgeView(badge: badge)
                case nil:
                    if let usage = subscription.usage, let quota = SubscriptionFormatting.quotaText(usage) {
                        Text(verbatim: "· " + quota)
                            .font(Typography.detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .fixedSize()
            .layoutPriority(1)
        }
    }
}

/// Capsule badge for a subscription's alert state.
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
