import Foundation
import OSLog
import Platform
import UserNotifications

/// Delivers system notifications through `UNUserNotificationCenter` when running inside
/// a bundled `.app`, lazily requesting `.alert` and `.sound` authorization on first post.
@MainActor
public final class LiveNotificationService: NotificationService {
    private var authorizationTask: Task<Bool, Error>?

    public init() {}

    public func post(_ notification: AppNotification) async throws(NotificationError) {
        // `UNUserNotificationCenter.current()` raises an Objective-C exception in unbundled
        // processes such as `swift test`.
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            Log.platform.debug("skipping system notification in unbundled process")
            throw .unbundled
        }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var status = settings.authorizationStatus

        if status == .notDetermined {
            let granted: Bool
            do {
                granted = try await requestAuthorization(center: center)
            } catch {
                Log.platform.error(
                    "requesting notification authorization failed: \(String(describing: error), privacy: .private)"
                )
                throw .deliveryFailed(String(describing: error))
            }
            guard granted else {
                Log.platform.info("system notification authorization denied by user")
                throw .permissionDenied
            }
            status = .authorized
        }

        guard status == .authorized || status == .provisional else {
            Log.platform.info(
                "system notification skipped; authorization status is \(status.rawValue, privacy: .public)")
            throw .permissionDenied
        }

        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: notification.id,
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
        } catch {
            Log.platform.error(
                "posting notification failed: \(String(describing: error), privacy: .private)"
            )
            throw .deliveryFailed(String(describing: error))
        }
    }

    private func requestAuthorization(center: UNUserNotificationCenter) async throws -> Bool {
        if let existing = authorizationTask {
            return try await existing.value
        }
        let task = Task<Bool, Error> { @MainActor in
            try await center.requestAuthorization(options: [.alert, .sound])
        }
        authorizationTask = task
        defer { authorizationTask = nil }
        return try await task.value
    }
}
