import Foundation

/// A user-facing system notification delivered via macOS Notification Center.
public struct AppNotification: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }
}

/// Failures returned when delivering a system notification.
public enum NotificationError: Error, Equatable, Sendable {
    case unbundled
    case permissionDenied
    case deliveryFailed(String)
}

extension PreferenceKey where Value == String {
    /// JSON-encoded array of recent `"<subscriptionID>:<expireEpochDay>"` tokens whose 3-day
    /// expiry reminder notification has already been posted.
    public static var notifiedSubscriptionExpiryTokens: Self {
        Self("notifications.notifiedSubscriptionExpiryTokens", default: "")
    }
}

/// Delivers system notifications outside the menu bar panel.
@MainActor
public protocol NotificationService: AnyObject {
    func post(_ notification: AppNotification) async throws(NotificationError)
}
