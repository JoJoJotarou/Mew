import Foundation
import Platform
import PlatformLive
import Testing

@MainActor
struct NotificationServiceTests {
    @Test func mockRecordsPostedNotificationsAndPropagatesFailure() async throws {
        let service = MockNotificationService()
        let first = AppNotification(id: "one", title: "Title 1", body: "Body 1")
        let second = AppNotification(id: "two", title: "Title 2", body: "Body 2")

        try await service.post(first)
        try await service.post(second)

        #expect(service.posted == [first, second])

        service.failure = .permissionDenied
        await #expect(throws: NotificationError.permissionDenied) {
            try await service.post(AppNotification(id: "three", title: "Title 3", body: "Body 3"))
        }
        #expect(service.posted.count == 2)
    }

    @Test func expiryTokensPreferenceDefaultsEmptyAndRoundTrips() {
        let preferences = MockPreferencesStore()
        #expect(preferences[.notifiedSubscriptionExpiryTokens].isEmpty)

        preferences[.notifiedSubscriptionExpiryTokens] = "[\"sub-1:20835\"]"
        #expect(preferences[.notifiedSubscriptionExpiryTokens] == "[\"sub-1:20835\"]")
    }

    @Test func liveNotificationServiceThrowsUnbundledInTests() async {
        let service = LiveNotificationService()
        await #expect(throws: NotificationError.unbundled) {
            try await service.post(AppNotification(id: "test", title: "Test", body: "Unbundled"))
        }
    }
}
