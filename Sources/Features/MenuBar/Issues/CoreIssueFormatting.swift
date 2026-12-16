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
        case .activeGroupAllTimedOut:
            return String(localized: "All nodes timed out", bundle: .module)
        case .selectedNodeTimedOut:
            return String(localized: "Selected node test timed out", bundle: .module)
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
        case .activeGroupAllTimedOut(let groupName):
            return String(localized: "No node in \(groupName) responded.", bundle: .module)
        case .selectedNodeTimedOut(let nodeName):
            return String(
                localized: "\(nodeName)'s latest latency test timed out. Retry or choose another node.", bundle: .module
            )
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
        case .restartCore:
            String(localized: "Restart", bundle: .module)
        }
    }
}
