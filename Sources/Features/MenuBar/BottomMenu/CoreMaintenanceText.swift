import Foundation
import Mihomo
import SwiftUI

/// Parses mihomo RFC3339 provider timestamps while ignoring Go's zero time.
enum ProviderTimestamp {
    static let goZeroTime = "0001-01-01T00:00:00Z"

    static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != goZeroTime else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    /// Returns the oldest non-zero timestamp across `rawTimestamps`, or `nil` if none are valid.
    static func oldest(in rawTimestamps: [String]) -> Date? {
        rawTimestamps.compactMap(parse).min()
    }
}

/// Localized relative-time and failure text helpers for the `Core ›` maintenance flyout.
enum CoreMaintenanceText {
    private static let justNowThreshold: TimeInterval = 60

    static func relativeTime(from date: Date, now: Date, languageIdentifier: String) -> Text {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < justNowThreshold {
            return Text("Just now", bundle: .module)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = Locale(identifier: languageIdentifier)
        return Text(verbatim: formatter.localizedString(for: date, relativeTo: now))
    }

    static func errorReason(_ error: MihomoError) -> String {
        switch error {
        case .unreachable(let detail):
            return detail.isEmpty
                ? String(localized: "Core is unreachable.", bundle: .module)
                : detail
        case .timedOut:
            return String(localized: "Request timed out.", bundle: .module)
        case .cancelled:
            return String(localized: "Request was cancelled.", bundle: .module)
        case .unauthorized:
            return String(localized: "Controller authorization failed.", bundle: .module)
        case .rejected(let status, let message):
            let code = String(status)
            if let message, !message.isEmpty {
                return String(localized: "HTTP \(code): \(message)", bundle: .module)
            } else {
                return String(localized: "HTTP error \(code).", bundle: .module)
            }
        case .malformed(_, let problem):
            return problem
        }
    }

    static func providerFailuresTooltip(_ failures: [(name: String, error: MihomoError)]) -> String {
        failures
            .map { "\($0.name): \(errorReason($0.error))" }
            .joined(separator: "\n")
    }
}
