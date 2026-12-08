import DesignSystem
import Runtime
import SwiftUI

extension CoreIssue.Severity {
    var color: Color {
        switch self {
        case .blocking: Color(nsColor: Palette.critical)
        case .warning: Color(nsColor: Palette.warning)
        }
    }

    var onColor: Color {
        switch self {
        case .blocking: Color(nsColor: Palette.onCritical)
        case .warning: Color(nsColor: Palette.onWarning)
        }
    }

    /// Distinct non-color glyph so severity never relies on hue alone.
    var symbolName: String {
        switch self {
        case .blocking: "exclamationmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    var localizedLabel: String {
        switch self {
        case .blocking:
            String(localized: "Error", bundle: .module)
        case .warning:
            String(localized: "Warning", bundle: .module)
        }
    }
}

extension CoreIssue {
    var localizedTitle: String {
        switch kind {
        case .portInUse(let port):
            let portText = String(port)
            return String(localized: "Port \(portText) is in use", bundle: .module)
        case .invalidPort:
            return String(localized: "Invalid port configuration", bundle: .module)
        case .profileReadFailed:
            return String(localized: "Profile failed to load", bundle: .module)
        case .profileCompositionFailed:
            return String(localized: "Profile configuration invalid", bundle: .module)
        case .coreStartFailed:
            return String(localized: "Core failed to start", bundle: .module)
        case .subscriptionLoadFailed:
            return String(localized: "Subscriptions failed to load", bundle: .module)
        case .subscriptionUpdateFailed:
            return String(localized: "Subscription update failed", bundle: .module)
        case .subscriptionExpired:
            return String(localized: "Subscription expired", bundle: .module)
        case .subscriptionExhausted:
            return String(localized: "Subscription quota exhausted", bundle: .module)
        case .subscriptionExpiringSoon:
            return String(localized: "Subscription expiring soon", bundle: .module)
        case .subscriptionLowTraffic:
            return String(localized: "Subscription traffic low", bundle: .module)
        case .activeGroupAllTimedOut:
            return String(localized: "All nodes timed out", bundle: .module)
        }
    }

    var localizedDetail: String {
        switch kind {
        case .portInUse:
            return String(
                localized: "Quit the app using the port, or change it in Settings.",
                bundle: .module
            )
        case .invalidPort, .coreStartFailed:
            return String(localized: "Check ports and logs in Settings.", bundle: .module)
        case .profileReadFailed:
            return String(localized: "Check or re-import the active subscription.", bundle: .module)
        case .profileCompositionFailed:
            return String(localized: "Check or update the active subscription.", bundle: .module)
        case .subscriptionLoadFailed:
            return String(localized: "Open Subscriptions to inspect the error.", bundle: .module)
        case .subscriptionUpdateFailed(_, let name):
            return String(localized: "Failed to update \(name).", bundle: .module)
        case .subscriptionExpired(_, let name):
            return String(localized: "\(name) has expired.", bundle: .module)
        case .subscriptionExhausted(_, let name):
            return String(localized: "\(name) has no traffic left.", bundle: .module)
        case .subscriptionExpiringSoon(_, let name):
            return String(localized: "\(name) is expiring soon.", bundle: .module)
        case .subscriptionLowTraffic(_, let name):
            return String(localized: "\(name) is running low on traffic.", bundle: .module)
        case .activeGroupAllTimedOut(let groupName):
            return String(localized: "No node in \(groupName) responded.", bundle: .module)
        }
    }
}

extension CoreIssue.Action {
    var inlineLabel: String {
        switch self {
        case .openSettings:
            String(localized: "Settings", bundle: .module)
        case .openSubscriptions:
            String(localized: "Subscriptions", bundle: .module)
        case .retrySubscriptionUpdate:
            String(localized: "Retry", bundle: .module)
        case .restartCore:
            String(localized: "Restart", bundle: .module)
        }
    }

    var flyoutButtonLabel: String {
        switch self {
        case .openSettings:
            String(localized: "Open Settings", bundle: .module)
        case .openSubscriptions:
            String(localized: "Manage", bundle: .module)
        case .retrySubscriptionUpdate:
            String(localized: "Retry", bundle: .module)
        case .restartCore:
            String(localized: "Restart", bundle: .module)
        }
    }
}
