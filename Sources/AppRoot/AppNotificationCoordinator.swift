import Foundation
import OSLog
import Observation
import Platform
import Profiles
import Runtime
import os

/// Observes blocking failures and near-expiry active subscriptions to deliver concise
/// system notifications without repeating active episodes or disturbing the user on recovery.
@MainActor
public final class AppNotificationCoordinator {
    /// System notifications fire within 3 days of expiry; the menu bar row badge warns earlier (7 days).
    private static let expiryReminderWindowSeconds: TimeInterval = 3 * 86_400
    public static let maxStoredExpiryTokens = 32

    private struct PendingPost {
        let notification: AppNotification
        let expiryToken: String?
    }

    private let notifications: any NotificationService
    private let preferences: any PreferencesStore
    private let now: @Sendable () -> Date
    private let coreState: @MainActor () -> CoreState
    private let hasSubscriptionLoadError: @MainActor () -> Bool
    private let activeSubscription: @MainActor () -> Subscription?
    private let externalSystemProxyDisableCount: @MainActor () -> UInt64
    private let isPanelOpen: @MainActor () -> Bool

    private var isRunning = false
    private var observationGeneration: UInt64 = 0
    private var drainGeneration: UInt64 = 0
    private var handledBlockingIssueIDs: Set<String> = []
    private var lastObservedExternalSystemProxyDisableCount: UInt64?
    private var sessionAttemptedExpiryTokens: Set<String> = []
    private var pendingPosts: [PendingPost] = []
    private var drainTask: Task<Void, Never>?
    private let pendingObservations = OSAllocatedUnfairLock(initialState: 0)

    public init(
        notifications: any NotificationService,
        preferences: any PreferencesStore,
        now: @escaping @Sendable () -> Date,
        coreState: @escaping @MainActor () -> CoreState,
        hasSubscriptionLoadError: @escaping @MainActor () -> Bool,
        activeSubscription: @escaping @MainActor () -> Subscription?,
        externalSystemProxyDisableCount: @escaping @MainActor () -> UInt64 = { 0 },
        isPanelOpen: @escaping @MainActor () -> Bool
    ) {
        self.notifications = notifications
        self.preferences = preferences
        self.now = now
        self.coreState = coreState
        self.hasSubscriptionLoadError = hasSubscriptionLoadError
        self.activeSubscription = activeSubscription
        self.externalSystemProxyDisableCount = externalSystemProxyDisableCount
        self.isPanelOpen = isPanelOpen
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        observationGeneration &+= 1
        observe(generation: observationGeneration)
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        observationGeneration &+= 1
        drainGeneration &+= 1
        pendingPosts.removeAll()
        drainTask?.cancel()
        drainTask = nil
        handledBlockingIssueIDs.removeAll()
        lastObservedExternalSystemProxyDisableCount = nil
        sessionAttemptedExpiryTokens.removeAll()
        pendingObservations.withLock { $0 = 0 }
    }

    #if DEBUG
        /// Waits until all queued observation passes and notification posts have completed.
        public func settleForTesting() async {
            while pendingObservations.withLock({ $0 > 0 }) || drainTask != nil {
                if let task = drainTask {
                    await task.value
                } else {
                    await Task.yield()
                }
            }
        }
    #endif

    private func evaluate() {
        guard isRunning else { return }
        let currentCoreState = coreState()
        let subscriptionLoadFailed = hasSubscriptionLoadError()
        let activeSub = activeSubscription()
        let currentExternalDisableCount = externalSystemProxyDisableCount()
        let panelOpen = isPanelOpen()

        evaluateBlockingIssues(
            coreState: currentCoreState,
            subscriptionLoadFailed: subscriptionLoadFailed,
            panelOpen: panelOpen
        )
        evaluateExternalSystemProxyDisable(currentExternalDisableCount)
        evaluateSubscriptionExpiry(activeSub)
    }

    private func observe(generation: UInt64) {
        guard isRunning, observationGeneration == generation else { return }
        let pendingObservations = self.pendingObservations
        withObservationTracking {
            evaluate()
        } onChange: { [weak self] in
            pendingObservations.withLock { $0 += 1 }
            Task { @MainActor [weak self] in
                self?.handleObservedChange(generation: generation)
            }
        }
    }

    private func handleObservedChange(generation: UInt64) {
        pendingObservations.withLock { $0 = max(0, $0 - 1) }
        observe(generation: generation)
    }

    private func evaluateBlockingIssues(
        coreState: CoreState,
        subscriptionLoadFailed: Bool,
        panelOpen: Bool
    ) {
        var blockingIssues = CoreIssue.from(coreState: coreState).filter { $0.severity == .blocking }
        if subscriptionLoadFailed {
            blockingIssues.append(
                CoreIssue(
                    severity: .blocking,
                    source: .subscription,
                    kind: .subscriptionLoadFailed,
                    action: .openSubscriptions
                )
            )
        }

        let activeIDs = Set(blockingIssues.map(\.id))
        // Clear resolved issues silently so future episodes notify again without recovery spam.
        handledBlockingIssueIDs.formIntersection(activeIDs)

        for issue in blockingIssues where !handledBlockingIssueIDs.contains(issue.id) {
            guard let notification = Self.blockingNotification(for: issue) else { continue }
            // Mark as seen even when the panel is open so closing the panel later won't replay it.
            handledBlockingIssueIDs.insert(issue.id)
            guard !panelOpen else { continue }
            enqueue(PendingPost(notification: notification, expiryToken: nil))
        }
    }

    private func evaluateExternalSystemProxyDisable(_ count: UInt64) {
        guard let previous = lastObservedExternalSystemProxyDisableCount else {
            lastObservedExternalSystemProxyDisableCount = count
            return
        }
        guard count != previous else { return }
        lastObservedExternalSystemProxyDisableCount = count
        enqueue(
            PendingPost(
                notification: AppNotification(
                    id: "takeover.systemProxy.disabledExternally",
                    title: String(localized: "System Proxy turned off", bundle: .module),
                    body: String(
                        localized: "System Proxy was turned off after an external change.",
                        bundle: .module
                    )
                ),
                expiryToken: nil
            )
        )
    }

    private func evaluateSubscriptionExpiry(_ subscription: Subscription?) {
        guard let subscription,
            let usage = subscription.usage,
            let expire = usage.expire,
            let days = usage.daysUntilExpiry(within: Self.expiryReminderWindowSeconds, now: now())
        else { return }

        let expireEpochDay = Int(expire.timeIntervalSince1970 / 86_400)
        let token = "\(subscription.id):\(expireEpochDay)"

        guard !sessionAttemptedExpiryTokens.contains(token) else { return }
        let persistedTokens = Self.decodeTokens(preferences[.notifiedSubscriptionExpiryTokens])
        guard !persistedTokens.contains(token) else { return }

        sessionAttemptedExpiryTokens.insert(token)

        let displayName = subscription.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = String(localized: "Subscription expiring soon", bundle: .module)
        let body: String
        if displayName.isEmpty {
            body = String(localized: "Active subscription expires in \(days) days.", bundle: .module)
        } else {
            body = String(localized: "\(displayName) expires in \(days) days.", bundle: .module)
        }

        enqueue(
            PendingPost(
                notification: AppNotification(
                    id: "subscription.expiry.\(token)",
                    title: title,
                    body: body
                ),
                expiryToken: token
            )
        )
    }

    private func enqueue(_ post: PendingPost) {
        pendingPosts.append(post)
        guard drainTask == nil else { return }

        drainGeneration &+= 1
        let myGeneration = drainGeneration
        let service = notifications
        drainTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.drainGeneration == myGeneration {
                    self.drainTask = nil
                }
            }
            while let self,
                self.isRunning,
                self.drainGeneration == myGeneration,
                !Task.isCancelled,
                !self.pendingPosts.isEmpty
            {
                let next = self.pendingPosts.removeFirst()
                guard !Task.isCancelled else { break }
                do {
                    try await service.post(next.notification)
                    if let token = next.expiryToken, self.isRunning, self.drainGeneration == myGeneration {
                        self.recordNotifiedExpiryToken(token)
                    }
                } catch {
                    Log.app.warning(
                        "notification delivery failed for \(next.notification.id, privacy: .private): \(String(describing: error), privacy: .private)"
                    )
                }
            }
        }
    }

    private func recordNotifiedExpiryToken(_ token: String) {
        var tokens = Self.decodeTokens(preferences[.notifiedSubscriptionExpiryTokens])
        guard !tokens.contains(token) else { return }
        tokens.append(token)
        if tokens.count > Self.maxStoredExpiryTokens {
            tokens.removeFirst(tokens.count - Self.maxStoredExpiryTokens)
        }
        if let encoded = Self.encodeTokens(tokens) {
            preferences[.notifiedSubscriptionExpiryTokens] = encoded
        }
    }

    private static func blockingNotification(for issue: CoreIssue) -> AppNotification? {
        let title: String
        let body: String

        switch issue.kind {
        case .portInUse(let port):
            let portText = String(port)
            title = String(localized: "Port \(portText) is in use", bundle: .module)
            body = String(
                localized: "Quit the app using the port, or change it in Settings.",
                bundle: .module
            )
        case .invalidPort:
            title = String(localized: "Invalid port configuration", bundle: .module)
            body = String(localized: "Check ports and logs in Settings.", bundle: .module)
        case .profileReadFailed:
            title = String(localized: "Profile failed to load", bundle: .module)
            body = String(localized: "Check or re-import the active subscription.", bundle: .module)
        case .profileCompositionFailed:
            title = String(localized: "Profile configuration invalid", bundle: .module)
            body = String(localized: "Check or update the active subscription.", bundle: .module)
        case .coreStartFailed:
            title = String(localized: "Core failed to start", bundle: .module)
            body = String(localized: "Check ports and logs in Settings.", bundle: .module)
        case .subscriptionLoadFailed:
            title = String(localized: "Subscriptions failed to load", bundle: .module)
            body = String(localized: "Open Subscriptions to inspect the error.", bundle: .module)
        case .activeGroupAllTimedOut, .selectedNodeTimedOut:
            return nil
        }

        return AppNotification(id: "issue.\(issue.id)", title: title, body: body)
    }

    private static func decodeTokens(_ raw: String) -> [String] {
        guard !raw.isEmpty, let data = raw.data(using: .utf8) else { return [] }
        do {
            return try JSONDecoder().decode([String].self, from: data)
        } catch {
            Log.app.warning("corrupted expiry notification tokens; resetting store")
            return []
        }
    }

    private static func encodeTokens(_ tokens: [String]) -> String? {
        guard let data = try? JSONEncoder().encode(tokens),
            let string = String(data: data, encoding: .utf8)
        else { return nil }
        return string
    }
}
