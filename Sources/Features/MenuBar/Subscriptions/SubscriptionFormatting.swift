import DesignSystem
import Foundation
import Profiles
import SwiftUI

/// Status badge shown on the main panel's active subscription row instead of quota.
enum SubscriptionBadge: Equatable {
    case updating
    case failed
    case expired
    case expiresSoon(days: Int)
    case lowTraffic(percentLeft: Int)
}

/// Urgency level for a subscription's remaining quota or expiry date.
enum SubscriptionAlert: Equatable {
    case warning
    case critical

    var color: Color {
        switch self {
        case .warning: Color(nsColor: Palette.warning)
        case .critical: Color(nsColor: Palette.critical)
        }
    }
}

/// Formats subscription quota, alerts, expiry dates, relative timestamps, and failure reasons
/// for the menu bar panel and flyout without touching `Date()` directly.
enum SubscriptionFormatting {
    static let expiryWarningSeconds: TimeInterval = 7 * 86_400
    static let lowTrafficWarningFraction = 0.15
    static let lowTrafficCriticalFraction = 0.05

    private static let expiryDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    /// Validates that `raw` is a non-empty HTTPS URL with a non-empty host.
    static func validateHTTPSURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let url = URL(string: trimmed),
            url.scheme?.lowercased() == "https",
            let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    static func usedBytes(_ usage: SubscriptionUsage) -> Int64? {
        guard usage.upload != nil || usage.download != nil else { return nil }
        let (sum, overflow) = (usage.upload ?? 0).addingReportingOverflow(usage.download ?? 0)
        return overflow ? .max : sum
    }

    static func fractionUsed(_ usage: SubscriptionUsage) -> Double? {
        guard let total = usage.total, total > 0, let used = usedBytes(usage) else { return nil }
        return min(max(Double(used) / Double(total), 0), 1)
    }

    static func remainingFraction(_ usage: SubscriptionUsage) -> Double? {
        guard let total = usage.total, total > 0, let used = usedBytes(usage) else { return nil }
        let remaining = max(total - used, 0)
        return Double(remaining) / Double(total)
    }

    static func trafficAlert(_ usage: SubscriptionUsage) -> SubscriptionAlert? {
        guard let remaining = remainingFraction(usage) else { return nil }
        if remaining <= lowTrafficCriticalFraction { return .critical }
        if remaining <= lowTrafficWarningFraction { return .warning }
        return nil
    }

    static func expiryAlert(_ expire: Date, now: Date) -> SubscriptionAlert? {
        let remaining = expire.timeIntervalSince(now)
        if remaining <= 0 { return .critical }
        if remaining <= expiryWarningSeconds { return .warning }
        return nil
    }

    /// Resolves the highest-priority badge for `subscription` (`updating > failed > expired > expiresSoon > lowTraffic`).
    static func badge(for subscription: Subscription, isUpdating: Bool, now: Date) -> SubscriptionBadge? {
        if isUpdating { return .updating }
        if subscription.lastFailure != nil { return .failed }
        guard let usage = subscription.usage else { return nil }
        if let expire = usage.expire {
            let remaining = expire.timeIntervalSince(now)
            if remaining <= 0 { return .expired }
            if remaining <= expiryWarningSeconds {
                let days = max(1, Int(ceil(remaining / 86_400)))
                return .expiresSoon(days: days)
            }
        }
        if let remaining = remainingFraction(usage), remaining <= lowTrafficWarningFraction {
            let percent = max(0, Int((remaining * 100).rounded()))
            return .lowTraffic(percentLeft: percent)
        }
        return nil
    }

    static func quotaText(_ usage: SubscriptionUsage) -> String? {
        let style = ByteCountStyle()
        let used = usedBytes(usage)
        if let used, let total = usage.total, total > 0 {
            return "\(style.format(used)) / \(style.format(total))"
        }
        if let used {
            return style.format(used)
        }
        if let total = usage.total, total > 0 {
            return "— / \(style.format(total))"
        }
        return nil
    }

    static func expiryDateText(_ expire: Date) -> String {
        expiryDateFormatter.string(from: expire)
    }

    static func relativeTimeText(since date: Date, now: Date) -> Text {
        Text(verbatim: relativeTimeString(since: date, now: now))
    }

    static func relativeTimeString(since date: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 {
            return String(localized: "Just now", bundle: .module)
        }
        if elapsed < 3_600 {
            let minutes = max(1, Int(elapsed / 60))
            return String(localized: "\(minutes) min ago", bundle: .module)
        }
        if elapsed < 86_400 {
            let hours = max(1, Int(elapsed / 3_600))
            return String(localized: "\(hours) hr ago", bundle: .module)
        }
        let days = max(1, Int(elapsed / 86_400))
        return String(localized: "\(days) days ago", bundle: .module)
    }

    static func failureReasonText(_ reason: SubscriptionError) -> Text {
        Text(verbatim: failureReasonString(reason))
    }

    static func failureReasonString(_ reason: SubscriptionError) -> String {
        switch reason {
        case .notHTTPS:
            String(localized: "The address is not HTTPS.", bundle: .module)
        case .redirectedToNonHTTPS:
            String(localized: "The server redirected to an address that is not HTTPS.", bundle: .module)
        case .tooLarge(let limit):
            String(localized: "The profile is larger than \(ByteCountStyle().format(Int64(limit))).", bundle: .module)
        case .httpStatus(let status):
            String(localized: "HTTP error \(String(status))", bundle: .module)
        case .timedOut:
            String(localized: "Connection timed out", bundle: .module)
        case .unreachable(_, let problem):
            problem
        case .invalidProfile:
            String(localized: "The server sent a profile that can’t be read.", bundle: .module)
        }
    }

    static func accessibilityValue(for subscription: Subscription, isUpdating: Bool, now: Date) -> String {
        var parts: [String] = []
        if let usage = subscription.usage {
            let quota = quotaText(usage)
            if let quota {
                parts.append(quota)
            }
            if trafficAlert(usage) != nil, let remaining = remainingFraction(usage) {
                let percent = "\(max(0, Int((remaining * 100).rounded())))%"
                parts.append(String(localized: "\(percent) left", bundle: .module))
            }
            if let expire = usage.expire {
                let date = expiryDateText(expire)
                if expiryAlert(expire, now: now) == .critical {
                    parts.append(String(localized: "Expired \(date)", bundle: .module))
                } else {
                    parts.append(String(localized: "Expires \(date)", bundle: .module))
                }
            } else if quota != nil {
                parts.append(String(localized: "No expiry", bundle: .module))
            }
        }
        if parts.isEmpty {
            parts.append(String(localized: "No usage info", bundle: .module))
        }
        if isUpdating {
            parts.append(String(localized: "Updating…", bundle: .module))
        } else if let failure = subscription.lastFailure {
            let reason = failureReasonString(failure.reason)
            let ago = relativeTimeString(since: failure.date, now: now)
            parts.append(String(localized: "Update failed: \(reason) · \(ago)", bundle: .module))
        } else if let lastUpdated = subscription.lastUpdated {
            parts.append(relativeTimeString(since: lastUpdated, now: now))
        }
        return parts.joined(separator: ", ")
    }
}

/// Compact mini spinner sized to sit inside a panel or flyout row.
struct SmallSpinner: View {
    var label = Text("Updating…", bundle: .module)

    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .accessibilityLabel(label)
    }
}

/// Capsule status badge matching `DESIGN.md` (`Typography.badge`, palette fill and on-color).
struct PanelBadge: View {
    enum Tone {
        case accent
        case critical
        case warning
    }

    let text: Text
    let tone: Tone

    var body: some View {
        text
            .font(Typography.badge)
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(fill, in: .capsule)
            .fixedSize()
    }

    private var fill: Color {
        switch tone {
        case .accent: Color.accentColor
        case .critical: Color(nsColor: Palette.critical)
        case .warning: Color(nsColor: Palette.warning)
        }
    }

    private var ink: Color {
        switch tone {
        case .accent: Color(nsColor: Palette.onAccent)
        case .critical: Color(nsColor: Palette.onCritical)
        case .warning: Color(nsColor: Palette.onWarning)
        }
    }
}
