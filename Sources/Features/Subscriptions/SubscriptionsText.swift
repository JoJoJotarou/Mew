import DesignSystem
import Foundation
import Profiles
import SwiftUI

/// How the Subscriptions page words errors and interval labels.
enum SubscriptionsText {
    /// Why the list could not be read or saved, naming the file.
    static func problem(_ error: ProfileStoreError) -> Text {
        Text(verbatim: problemString(error))
    }

    static func problemString(_ error: ProfileStoreError) -> String {
        switch error {
        case .unreadable(let path, let problem):
            String(localized: "\(path) can’t be opened: \(problem)", bundle: .module)
        case .corrupt(let path, let problem):
            String(localized: "\(path) is damaged: \(problem)", bundle: .module)
        case .unwritable(let path, let problem):
            String(localized: "\(path) can’t be saved: \(problem)", bundle: .module)
        case .invalidID(let id):
            String(localized: "A subscription has an id that can’t name a folder: \(id)", bundle: .module)
        case .duplicateID(let id):
            String(localized: "Two subscriptions share the id \(id)", bundle: .module)
        }
    }

    /// "Update failed on Dec 6, 2026 at 9:41 AM", then the reason on a line of its own,
    /// worded like the system's own errors that `unreachable` carries.
    static func failure(_ failure: SubscriptionFailure, dateFormat: Date.FormatStyle) -> Text {
        let date = failure.date.formatted(dateFormat)
        return Text("Update failed on \(date)", bundle: .module) + Text(verbatim: "\n" + reason(failure.reason))
    }

    static func reason(_ reason: SubscriptionError) -> String {
        switch reason {
        case .notHTTPS:
            String(localized: "The address is not HTTPS.", bundle: .module)
        case .redirectedToNonHTTPS:
            String(localized: "The server redirected to an address that is not HTTPS.", bundle: .module)
        case .tooLarge(let limit):
            String(localized: "The profile is larger than \(ByteCountStyle().format(Int64(limit))).", bundle: .module)
        case .httpStatus(let status):
            String(localized: "The server answered with HTTP error \(String(status)).", bundle: .module)
        case .timedOut:
            String(localized: "The server didn’t answer in time.", bundle: .module)
        case .unreachable(_, let problem):
            problem
        case .invalidProfile:
            String(localized: "The server sent a profile that can’t be read.", bundle: .module)
        }
    }

    static func inputError(_ error: SubscriptionInputError) -> String {
        switch error {
        case .empty:
            String(localized: "Enter a subscription URL.", bundle: .module)
        case .invalidURL:
            String(localized: "Enter a valid HTTPS URL.", bundle: .module)
        case .notHTTPS:
            String(localized: "The address is not HTTPS.", bundle: .module)
        }
    }

    static func clipboardError(_ error: SubscriptionInputError) -> String {
        switch error {
        case .empty:
            String(localized: "The clipboard does not contain a URL.", bundle: .module)
        case .invalidURL:
            String(localized: "The clipboard does not contain a valid HTTPS URL.", bundle: .module)
        case .notHTTPS:
            String(localized: "The clipboard URL must use HTTPS.", bundle: .module)
        }
    }

    static var emptyNameError: String {
        String(localized: "Subscription name cannot be empty.", bundle: .module)
    }

    static func interval(_ interval: TimeInterval?) -> Text {
        guard let interval else {
            return Text("Automatic", bundle: .module)
        }
        let hours = max(Int((interval / 3_600).rounded()), 1)
        if hours == 1 {
            return Text("Every 1 hour", bundle: .module)
        }
        if hours >= 48, hours.isMultiple(of: 24) {
            let days = hours / 24
            return Text("Every \(days) days", bundle: .module)
        }
        return Text("Every \(hours) hours", bundle: .module)
    }
}
