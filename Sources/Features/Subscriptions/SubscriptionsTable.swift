import DesignSystem
import Profiles
import SwiftUI

enum UpdateIntervalPreset: CaseIterable, Identifiable {
    case automatic
    case oneHour
    case sixHours
    case twelveHours
    case twentyFourHours
    case sevenDays

    var id: Self { self }

    var interval: TimeInterval? {
        switch self {
        case .automatic: nil
        case .oneHour: 3_600
        case .sixHours: 6 * 3_600
        case .twelveHours: 12 * 3_600
        case .twentyFourHours: 24 * 3_600
        case .sevenDays: 7 * 24 * 3_600
        }
    }

    var menuLabel: Text {
        switch self {
        case .automatic: Text("Automatic", bundle: .module)
        case .oneHour: Text("Every 1 Hour", bundle: .module)
        case .sixHours: Text("Every 6 Hours", bundle: .module)
        case .twelveHours: Text("Every 12 Hours", bundle: .module)
        case .twentyFourHours: Text("Every 24 Hours", bundle: .module)
        case .sevenDays: Text("Every 7 Days", bundle: .module)
        }
    }
}

/// One row per subscription, in the user's order, with drag reorder and context actions.
struct SubscriptionsTable: View {
    let subscriptions: [Subscription]
    let activeID: String
    let updatingIDs: Set<String>
    @Binding var selectedID: Subscription.ID?
    let onActivate: (String) -> Void
    let onUpdate: (String) -> Void
    let onSetUpdateInterval: (String, TimeInterval?) -> Void
    let onRequestRename: (Subscription) -> Void
    let onRequestDelete: (Subscription) -> Void
    let onMove: ([String], Int) -> Void

    var body: some View {
        Table(of: Subscription.self, selection: $selectedID) {
            TableColumn(Text("Name", bundle: .module)) { subscription in
                let isActive = subscription.id == activeID
                HStack(spacing: 6) {
                    Text(verbatim: subscription.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(Text(verbatim: subscription.name))
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .help(Text("Active subscription", bundle: .module))
                            .accessibilityLabel(Text("Active", bundle: .module))
                    }
                }
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
            .width(min: 100, ideal: 145)

            TableColumn(Text("Usage", bundle: .module)) { subscription in
                UsageCell(usage: subscription.usage)
            }
            .width(min: 90, ideal: 120)

            TableColumn(Text("Expires", bundle: .module)) { subscription in
                if let expire = subscription.usage?.expire {
                    Text(expire, format: Date.FormatStyle(date: .numeric, time: .omitted))
                        .monospacedDigit()
                } else {
                    MissingValue()
                }
            }
            .width(min: 75, ideal: 85)

            TableColumn(Text("Update Interval", bundle: .module)) { subscription in
                SubscriptionsText.interval(subscription.updateInterval)
                    .lineLimit(1)
            }
            .width(min: 85, ideal: 100)

            TableColumn(Text("Last Updated", bundle: .module)) { subscription in
                if updatingIDs.contains(subscription.id) {
                    ProgressView()
                        .controlSize(.small)
                        .help(Text("Updating subscription", bundle: .module))
                        .accessibilityLabel(Text("Updating", bundle: .module))
                } else {
                    LastUpdatedCell(lastUpdated: subscription.lastUpdated, failure: subscription.lastFailure)
                }
            }
            .width(min: 130, ideal: 175)
        } rows: {
            ForEach(subscriptions) { subscription in
                TableRow(subscription)
                    .draggable(subscription.id)
            }
            .dropDestination(for: String.self) { index, droppedIDs in
                onMove(droppedIDs, index)
            }
        }
        .alternatingRowBackgrounds()
        .contextMenu(forSelectionType: Subscription.ID.self) { ids in
            if ids.count == 1,
                let id = ids.first,
                let index = subscriptions.firstIndex(where: { $0.id == id })
            {
                let subscription = subscriptions[index]
                Button {
                    onActivate(id)
                } label: {
                    Text("Set as Active", bundle: .module)
                }
                .disabled(id == activeID)

                Button {
                    onUpdate(id)
                } label: {
                    Text("Update Now", bundle: .module)
                }
                .disabled(updatingIDs.contains(id))

                Menu {
                    Picker(
                        selection: Binding<UpdateIntervalPreset?>(
                            get: { UpdateIntervalPreset.allCases.first { $0.interval == subscription.updateInterval } },
                            set: { preset in
                                if let preset {
                                    onSetUpdateInterval(id, preset.interval)
                                }
                            }
                        )
                    ) {
                        ForEach(UpdateIntervalPreset.allCases) { preset in
                            preset.menuLabel
                                .tag(Optional(preset))
                        }
                    } label: {
                        Text("Update Interval", bundle: .module)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text("Update Interval", bundle: .module)
                }

                Button {
                    onRequestRename(subscription)
                } label: {
                    Text("Rename…", bundle: .module)
                }

                Divider()

                Button {
                    onMove([id], index - 1)
                } label: {
                    Text("Move Up", bundle: .module)
                }
                .disabled(index == 0)

                Button {
                    onMove([id], index + 2)
                } label: {
                    Text("Move Down", bundle: .module)
                }
                .disabled(index >= subscriptions.count - 1)

                Divider()

                Button(role: .destructive) {
                    onRequestDelete(subscription)
                } label: {
                    Text("Delete…", bundle: .module)
                }
            }
        } primaryAction: { ids in
            if let id = ids.first {
                onActivate(id)
            }
        }
        .onDeleteCommand {
            if let selectedID,
                let subscription = subscriptions.first(where: { $0.id == selectedID })
            {
                onRequestDelete(subscription)
            }
        }
    }
}

/// "12 GB / 100 GB": used is upload plus download. Either side the server left out shows
/// as "—"; no usage at all is a single "—".
private struct UsageCell: View {
    let usage: SubscriptionUsage?

    var body: some View {
        let used = usage.flatMap(Self.used)
        let total = usage?.total
        if used == nil, total == nil {
            MissingValue()
        } else if let total {
            HStack(spacing: 0) {
                amount(used)
                Text(verbatim: " / ")
                amount(total)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.spoken(used: used, total: total))
        } else {
            amount(used)
        }
    }

    @ViewBuilder private func amount(_ bytes: Int64?) -> some View {
        if let bytes {
            Text(bytes, format: .bytes)
                .monospacedDigit()
        } else {
            MissingValue()
        }
    }

    private static func spoken(used: Int64?, total: Int64) -> Text {
        let total = ByteCountStyle().format(total)
        guard let used else { return Text("\(total) in total", bundle: .module) }
        return Text("\(ByteCountStyle().format(used)) of \(total) used", bundle: .module)
    }

    private static func used(_ usage: SubscriptionUsage) -> Int64? {
        guard usage.upload != nil || usage.download != nil else { return nil }
        let (sum, overflow) = (usage.upload ?? 0).addingReportingOverflow(usage.download ?? 0)
        return overflow ? .max : sum
    }
}

/// When the last update succeeded, then a critical glyph when the latest attempt failed,
/// its reason and time in the tooltip and the accessibility label.
private struct LastUpdatedCell: View {
    let lastUpdated: Date?
    let failure: SubscriptionFailure?

    var body: some View {
        HStack(spacing: 6) {
            if let lastUpdated {
                Text(lastUpdated, format: Self.dateFormat)
                    .monospacedDigit()
            } else {
                MissingValue()
            }
            if let failure {
                Spacer(minLength: 0)
                let description = SubscriptionsText.failure(failure, dateFormat: Self.dateFormat)
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: Palette.critical))
                    .help(description)
                    .accessibilityLabel(description)
            }
        }
    }

    private static let dateFormat = Date.FormatStyle(date: .numeric, time: .shortened)
}

/// DESIGN.md's missing value: "—" in the tertiary color, never a blank.
private struct MissingValue: View {
    var body: some View {
        Text(verbatim: "—")
            .foregroundStyle(.tertiary)
            .accessibilityLabel(Text("None", bundle: .module))
    }
}
