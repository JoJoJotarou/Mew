import AppRoot
import Foundation
import Observation
import Platform
import Profiles
import Runtime
import SubscriptionsFeature
import Testing

@MainActor
@Observable
private final class NotificationHarness {
    var coreState: CoreState = .stopped
    var hasSubscriptionLoadError = false
    var activeSubscription: Subscription?
    var externalSystemProxyDisableCount: UInt64 = 0
    var isPanelOpen = false
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AppNotificationCoordinatorTests {
    private func makeCoordinator(
        harness: NotificationHarness,
        notifications: MockNotificationService = MockNotificationService(),
        preferences: MockPreferencesStore = MockPreferencesStore(),
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
    ) -> AppNotificationCoordinator {
        AppNotificationCoordinator(
            notifications: notifications,
            preferences: preferences,
            now: now,
            coreState: { harness.coreState },
            hasSubscriptionLoadError: { harness.hasSubscriptionLoadError },
            activeSubscription: { harness.activeSubscription },
            externalSystemProxyDisableCount: { harness.externalSystemProxyDisableCount },
            isPanelOpen: { harness.isPanelOpen }
        )
    }

    @Test func blockingCoreFailurePostsOncePerEpisodeAndRecoveryPostsNothing() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        coordinator.start()  // Idempotent double-start.
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Core failure while panel is closed posts once.
        harness.coreState = .failed(.process(.portInUse(port: 7890, use: .mixed)))
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "issue.core.portInUse.7890")
        #expect(!notifications.posted[0].title.isEmpty)
        #expect(!notifications.posted[0].body.isEmpty)

        // Unrelated tracked changes while the same failure remains active do NOT re-post.
        harness.isPanelOpen = true
        await coordinator.settleForTesting()
        harness.isPanelOpen = false
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        // Recovery to .running posts nothing.
        harness.coreState = .running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        // Subsequent new failure episode with the same failure posts again.
        harness.coreState = .failed(.process(.portInUse(port: 7890, use: .mixed)))
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 2)
        #expect(notifications.posted[1].id == "issue.core.portInUse.7890")

        coordinator.stop()
    }

    @Test func blockingIssueWhilePanelIsOpenPostsNothingEvenAfterPanelCloses() async {
        let harness = NotificationHarness()
        harness.isPanelOpen = true
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()

        harness.coreState = .failed(.invalidPort(7890, use: .mixed))
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Closing the panel later must NOT spam the already-seen error.
        harness.isPanelOpen = false
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Only after resolving and occurring again while closed does it notify.
        harness.coreState = .stopped
        await coordinator.settleForTesting()
        harness.coreState = .failed(.invalidPort(7890, use: .mixed))
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "issue.core.invalidPort")

        coordinator.stop()
    }

    @Test func intentionalStoppedStartingAndRunningNeverNotify() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()

        let ports = CorePorts(mixed: 7890, controller: 9090)
        harness.coreState = .starting(profile: .standby, ports: ports)
        await coordinator.settleForTesting()

        harness.coreState = .running(
            CoreRunningInfo(profile: .standby, ports: ports, mode: .rule, overrides: [])
        )
        await coordinator.settleForTesting()

        harness.coreState = .stopped
        await coordinator.settleForTesting()

        #expect(notifications.posted.isEmpty)
        coordinator.stop()
    }

    @Test func subscriptionLoadFailurePostsOnceWhenPanelIsClosed() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()

        harness.hasSubscriptionLoadError = true
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "issue.subscription.loadFailed")

        // Still failed -> does not repeat.
        harness.isPanelOpen = true
        await coordinator.settleForTesting()
        harness.isPanelOpen = false
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        // Cleared -> no recovery notification.
        harness.hasSubscriptionLoadError = false
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        coordinator.stop()
    }

    @Test func activeSubscriptionExpiringInTwoDaysPostsOnceAndPersistsAcrossRestart() async throws {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        var subscription = Subscription(
            id: "sub-tokyo",
            name: "Tokyo",
            url: try #require(URL(string: "https://example.com/sub"))
        )
        subscription.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(2 * 86_400))

        let harness = NotificationHarness()
        harness.activeSubscription = subscription
        let preferences = MockPreferencesStore()
        let firstNotifications = MockNotificationService()

        let firstCoordinator = makeCoordinator(
            harness: harness,
            notifications: firstNotifications,
            preferences: preferences,
            now: { baseNow }
        )
        firstCoordinator.start()
        await firstCoordinator.settleForTesting()

        let expectedDay = Int(baseNow.addingTimeInterval(2 * 86_400).timeIntervalSince1970 / 86_400)
        let expectedToken = "sub-tokyo:\(expectedDay)"
        #expect(firstNotifications.posted.count == 1)
        #expect(firstNotifications.posted[0].id == "subscription.expiry.\(expectedToken)")
        #expect(firstNotifications.posted[0].body.contains("Tokyo"))
        #expect(preferences[.notifiedSubscriptionExpiryTokens].contains(expectedToken))

        firstCoordinator.stop()

        // Re-creating coordinator with the same persisted preferences must NOT re-send.
        let secondNotifications = MockNotificationService()
        let secondCoordinator = makeCoordinator(
            harness: harness,
            notifications: secondNotifications,
            preferences: preferences,
            now: { baseNow }
        )
        secondCoordinator.start()
        await secondCoordinator.settleForTesting()
        #expect(secondNotifications.posted.isEmpty)

        secondCoordinator.stop()
    }

    @Test func failedExpiryPostDoesNotPersistTokenAndRetriesOnNextSession() async throws {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        var subscription = Subscription(
            id: "sub-retry",
            name: "Singapore",
            url: try #require(URL(string: "https://example.com/sub"))
        )
        subscription.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(12 * 3_600))

        let harness = NotificationHarness()
        harness.activeSubscription = subscription
        let preferences = MockPreferencesStore()

        // First launch: notification permission denied -> must NOT burn the persisted token.
        let deniedNotifications = MockNotificationService()
        deniedNotifications.failure = .permissionDenied
        let firstCoordinator = makeCoordinator(
            harness: harness,
            notifications: deniedNotifications,
            preferences: preferences,
            now: { baseNow }
        )
        firstCoordinator.start()
        await firstCoordinator.settleForTesting()
        #expect(deniedNotifications.posted.isEmpty)
        #expect(preferences[.notifiedSubscriptionExpiryTokens].isEmpty)

        // Subsequent unrelated observation ticks in the same session do not spam retries.
        harness.isPanelOpen = true
        await firstCoordinator.settleForTesting()
        harness.isPanelOpen = false
        await firstCoordinator.settleForTesting()
        #expect(deniedNotifications.posted.isEmpty)
        firstCoordinator.stop()

        // Next session with permission granted -> delivers and persists token.
        let allowedNotifications = MockNotificationService()
        let secondCoordinator = makeCoordinator(
            harness: harness,
            notifications: allowedNotifications,
            preferences: preferences,
            now: { baseNow }
        )
        secondCoordinator.start()
        await secondCoordinator.settleForTesting()
        #expect(allowedNotifications.posted.count == 1)
        #expect(allowedNotifications.posted[0].body.contains("Singapore"))
        #expect(allowedNotifications.posted[0].body.contains("1"))
        #expect(!preferences[.notifiedSubscriptionExpiryTokens].isEmpty)

        secondCoordinator.stop()
    }

    @Test func corruptedExpiryTokenStoreRecoversCleanly() async throws {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        var subscription = Subscription(
            id: "sub-corrupt",
            name: "Berlin",
            url: try #require(URL(string: "https://example.com/sub"))
        )
        subscription.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(2 * 86_400))

        let harness = NotificationHarness()
        harness.activeSubscription = subscription
        let preferences = MockPreferencesStore()
        preferences[.notifiedSubscriptionExpiryTokens] = "{not-valid-json"
        let notifications = MockNotificationService()

        let coordinator = makeCoordinator(
            harness: harness,
            notifications: notifications,
            preferences: preferences,
            now: { baseNow }
        )
        coordinator.start()
        await coordinator.settleForTesting()

        #expect(notifications.posted.count == 1)
        let decoded = try JSONDecoder().decode(
            [String].self,
            from: Data(preferences[.notifiedSubscriptionExpiryTokens].utf8)
        )
        #expect(decoded.count == 1)
        #expect(decoded[0].hasPrefix("sub-corrupt:"))

        coordinator.stop()
    }

    @Test func stopCancelsPendingPostsAndIgnoresSubsequentChanges() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        harness.coreState = .failed(.process(.portInUse(port: 7890, use: .mixed)))
        // Stop immediately before drainTask runs.
        coordinator.stop()
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        harness.hasSubscriptionLoadError = true
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)
    }

    @Test func subscriptionExpiryWindowBoundariesAndNewCycleBehavior() async throws {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try #require(URL(string: "https://example.com/sub"))
        let harness = NotificationHarness()
        let preferences = MockPreferencesStore()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(
            harness: harness,
            notifications: notifications,
            preferences: preferences,
            now: { baseNow }
        )

        coordinator.start()
        await coordinator.settleForTesting()

        // 5 days out -> outside 3-day window, posts nothing.
        var sub = Subscription(id: "sub-cycle", name: "Osaka", url: url)
        sub.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(5 * 86_400))
        harness.activeSubscription = sub
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Already expired -> posts nothing.
        sub.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(-60))
        harness.activeSubscription = sub
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Exactly at 0 remaining -> posts nothing.
        sub.usage = SubscriptionUsage(expire: baseNow)
        harness.activeSubscription = sub
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // Within 3 days (1 day out) -> posts once.
        let firstExpire = baseNow.addingTimeInterval(1 * 86_400)
        sub.usage = SubscriptionUsage(expire: firstExpire)
        harness.activeSubscription = sub
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        // Switching to a new expiry date (> 1 day shifted, still within 3 days) posts for the new cycle.
        let shiftedExpire = baseNow.addingTimeInterval(2.5 * 86_400)
        sub.usage = SubscriptionUsage(expire: shiftedExpire)
        harness.activeSubscription = sub
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 2)
        #expect(notifications.posted[0].id != notifications.posted[1].id)

        coordinator.stop()
    }

    @Test func allBlockingIssueKindsProduceLocalizedTitlesAndBodies() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()

        let failures: [(CoreFailure, String)] = [
            (.process(.portInUse(port: 7890, use: .mixed)), "issue.core.portInUse.7890"),
            (.samePort(7890), "issue.core.invalidPort"),
            (.profileReadFailed(.unreadable(path: "/tmp/sub", problem: "missing")), "issue.core.profileReadFailed"),
            (.compositionFailed(.rootNotMapping), "issue.core.profileCompositionFailed"),
            (.verificationFailed("mismatch"), "issue.core.startFailed"),
        ]

        for (index, (failure, expectedID)) in failures.enumerated() {
            harness.coreState = .failed(failure)
            await coordinator.settleForTesting()
            #expect(notifications.posted.count == index + 1)
            #expect(notifications.posted.last?.id == expectedID)
            #expect(!(notifications.posted.last?.title.isEmpty ?? true))
            #expect(!(notifications.posted.last?.body.isEmpty ?? true))
        }

        coordinator.stop()
    }

    @Test func expiryTokenStoreCapsToRecentEntries() async throws {
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try #require(URL(string: "https://example.com/sub"))
        let harness = NotificationHarness()
        let preferences = MockPreferencesStore()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(
            harness: harness,
            notifications: notifications,
            preferences: preferences,
            now: { baseNow }
        )

        coordinator.start()
        await coordinator.settleForTesting()

        for index in 0..<40 {
            var sub = Subscription(id: "sub-\(index)", name: "Sub \(index)", url: url)
            sub.usage = SubscriptionUsage(expire: baseNow.addingTimeInterval(2 * 86_400))
            harness.activeSubscription = sub
            await coordinator.settleForTesting()
        }

        #expect(notifications.posted.count == 40)
        let raw = preferences[.notifiedSubscriptionExpiryTokens]
        let decoded = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
        #expect(decoded.count == AppNotificationCoordinator.maxStoredExpiryTokens)
        #expect(decoded.first?.hasPrefix("sub-8:") == true)
        #expect(decoded.last?.hasPrefix("sub-39:") == true)

        coordinator.stop()
    }

    @Test func appModelIntegrationNotifiesOnStartupFailureAndStopsCleanly() async {
        let process = MockCoreProcess { _, _ in
            .failure(.portInUse(port: 7890, use: .mixed))
        }
        let notifications = MockNotificationService()
        let model = AppModel(
            services: .mock(
                platform: .mock(notifications: notifications),
                coreProcess: process
            )
        )

        #expect(notifications.posted.isEmpty)

        model.start()
        await waitUntil(notifications) { !$0.isEmpty }
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "issue.core.portInUse.7890")

        await model.stop()
    }

    @Test func externalSystemProxyDisablePostsOncePerEventRegardlessOfPanelState() async {
        let harness = NotificationHarness()
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        // First external disable while panel is closed posts once.
        harness.externalSystemProxyDisableCount += 1
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "takeover.systemProxy.disabledExternally")
        #expect(!notifications.posted[0].title.isEmpty)
        #expect(!notifications.posted[0].body.isEmpty)

        // Unrelated panel toggles without a new external disable do not re-post.
        harness.isPanelOpen = true
        await coordinator.settleForTesting()
        harness.isPanelOpen = false
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)

        // External disable while panel is open still posts because there is no inline panel notice.
        harness.isPanelOpen = true
        await coordinator.settleForTesting()
        harness.externalSystemProxyDisableCount += 1
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 2)
        #expect(notifications.posted[1].id == "takeover.systemProxy.disabledExternally")

        coordinator.stop()
    }

    @Test func externalSystemProxyDisableBaselineAtStartDoesNotReplayHistoricalEvents() async {
        let harness = NotificationHarness()
        harness.externalSystemProxyDisableCount = 3
        let notifications = MockNotificationService()
        let coordinator = makeCoordinator(harness: harness, notifications: notifications)

        coordinator.start()
        await coordinator.settleForTesting()
        #expect(notifications.posted.isEmpty)

        harness.externalSystemProxyDisableCount = 4
        await coordinator.settleForTesting()
        #expect(notifications.posted.count == 1)
        #expect(notifications.posted[0].id == "takeover.systemProxy.disabledExternally")

        coordinator.stop()
    }

    @Test func appModelIntegrationNotifiesWhenSystemProxyDisabledExternally() async {
        let preferences = MockPreferencesStore()
        let monitor = MockSystemProxyMonitor()
        let helper = MockHelperClient(status: .enabled, linkedSystemProxyMonitor: monitor)
        let notifications = MockNotificationService()
        let model = AppModel(
            services: .mock(
                platform: .mock(preferences: preferences, notifications: notifications),
                helperClient: helper,
                systemProxyMonitor: monitor
            )
        )

        model.start()
        while !isRunning(model.core.state) {
            await Task.yield()
        }

        await model.takeover.setSystemProxyEnabled(true)
        #expect(model.takeover.isSystemProxyActive)
        #expect(notifications.posted.isEmpty)

        // Simulate another app (e.g. Clash Verge) clearing macOS global system proxy.
        monitor.emit(SystemProxySnapshot())
        await waitUntil(notifications) { $0.count == 1 }
        #expect(!model.takeover.isSystemProxyActive)
        #expect(model.takeover.notice == nil)
        #expect(model.takeover.externalSystemProxyDisableCount == 1)
        #expect(notifications.posted[0].id == "takeover.systemProxy.disabledExternally")

        // Re-enabling and getting externally cleared a second time notifies again.
        await model.takeover.setSystemProxyEnabled(true)
        await model.notifications.settleForTesting()

        monitor.emit(SystemProxySnapshot())
        await waitUntil(notifications) { $0.count == 2 }
        #expect(model.takeover.notice == nil)
        #expect(model.takeover.externalSystemProxyDisableCount == 2)
        #expect(notifications.posted[1].id == "takeover.systemProxy.disabledExternally")

        await model.stop()
    }

    private func isRunning(_ state: CoreState) -> Bool {
        if case .running = state { return true }
        return false
    }

    private func waitUntil(
        _ notifications: MockNotificationService,
        matches predicate: ([AppNotification]) -> Bool
    ) async {
        while !predicate(notifications.posted) {
            await withCheckedContinuation { continuation in
                withObservationTracking {
                    _ = notifications.posted
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}
