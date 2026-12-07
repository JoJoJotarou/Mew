import DesignSystem
import Profiles
import SwiftUI

/// One row per subscription, in the order given.
struct SubscriptionsTable: View {
    let subscriptions: [Subscription]

    var body: some View {
        Table(subscriptions) {
            TableColumn(Text("Name", bundle: .module)) { subscription in
                Text(verbatim: subscription.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(Text(verbatim: subscription.name))
            }
            .width(min: 120, ideal: 200)
            TableColumn(Text("Usage", bundle: .module)) { subscription in
                UsageCell(usage: subscription.usage)
            }
            .width(min: 110, ideal: 150)
            TableColumn(Text("Expires", bundle: .module)) { subscription in
                if let expire = subscription.usage?.expire {
                    Text(expire, format: Date.FormatStyle(date: .numeric, time: .omitted))
                        .monospacedDigit()
                } else {
                    MissingValue()
                }
            }
            .width(min: 90, ideal: 110)
            TableColumn(Text("Last Updated", bundle: .module)) { subscription in
                LastUpdatedCell(lastUpdated: subscription.lastUpdated, failure: subscription.lastFailure)
            }
            .width(min: 130, ideal: 170)
        }
        .alternatingRowBackgrounds()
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
