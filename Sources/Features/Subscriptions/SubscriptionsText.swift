import DesignSystem
import Foundation
import Profiles
import SwiftUI

/// How the Subscriptions page words what went wrong.
enum SubscriptionsText {
    /// Why the list could not be read, naming the file.
    static func problem(_ error: ProfileStoreError) -> Text {
        switch error {
        case .unreadable(let path, let problem):
            Text("\(path) can’t be opened: \(problem)", bundle: .module)
        case .corrupt(let path, let problem):
            Text("\(path) is damaged: \(problem)", bundle: .module)
        case .unwritable(let path, let problem):
            Text("\(path) can’t be saved: \(problem)", bundle: .module)
        case .invalidID(let id):
            Text("A subscription has an id that can’t name a folder: \(id)", bundle: .module)
        case .duplicateID(let id):
            Text("Two subscriptions share the id \(id)", bundle: .module)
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
}
