import AppKit
import Foundation
import Platform
import os

/// Permission-free observer for macOS System Settings (`com.apple.systempreferences`)
/// backed by `NSRunningApplication` and `NSWorkspace.didTerminateApplicationNotification`.
public final class LiveSystemSettingsMonitor: SystemSettingsMonitor, Sendable {
    public static let systemSettingsBundleIdentifier = "com.apple.systempreferences"

    private final class Subscription: Sendable {
        private struct State {
            var observer: (any NSObjectProtocol)?
            var isCancelled = false
        }

        private let continuation: AsyncStream<Void>.Continuation
        private let notificationCenter: NotificationCenter
        private let extractBundleIdentifier: @Sendable (Notification) -> String?
        // `NSObjectProtocol` observer token is non-Sendable; all reads and writes are
        // strictly serialized through this lock.
        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        init(
            continuation: AsyncStream<Void>.Continuation,
            notificationCenter: NotificationCenter,
            extractBundleIdentifier: @escaping @Sendable (Notification) -> String?
        ) {
            self.continuation = continuation
            self.notificationCenter = notificationCenter
            self.extractBundleIdentifier = extractBundleIdentifier
        }

        func start() {
            let extract = extractBundleIdentifier
            let observer = notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                guard extract(notification) == LiveSystemSettingsMonitor.systemSettingsBundleIdentifier else {
                    return
                }
                self?.yieldIfActive()
            }

            let kept = state.withLockUnchecked { state -> Bool in
                guard !state.isCancelled else { return false }
                state.observer = observer
                return true
            }
            if !kept {
                notificationCenter.removeObserver(observer)
            }
        }

        func cancel() {
            let observer = state.withLockUnchecked { state -> (any NSObjectProtocol)? in
                guard !state.isCancelled else { return nil }
                state.isCancelled = true
                let existing = state.observer
                state.observer = nil
                return existing
            }
            if let observer {
                notificationCenter.removeObserver(observer)
            }
            continuation.finish()
        }

        private func yieldIfActive() {
            let isCancelled = state.withLockUnchecked { $0.isCancelled }
            guard !isCancelled else { return }
            continuation.yield(())
        }
    }

    private struct CachedRunningState {
        var isRunning: Bool
        var hasEventUpdate = false
        var launchObserver: (any NSObjectProtocol)?
        var terminateObserver: (any NSObjectProtocol)?
    }

    private let workspaceNotificationCenter: NotificationCenter
    private let isRunningProvider: @Sendable () -> Bool
    private let extractBundleIdentifier: @Sendable (Notification) -> String?
    private let cachedRunningState: OSAllocatedUnfairLock<CachedRunningState>?
    private let subscriptions = OSAllocatedUnfairLock<[UUID: Subscription]>(initialState: [:])

    public convenience init() {
        self.init(
            workspaceNotificationCenter: NSWorkspace.shared.notificationCenter,
            isRunningProvider: {
                !NSRunningApplication.runningApplications(
                    withBundleIdentifier: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier
                ).isEmpty
            },
            extractBundleIdentifier: LiveSystemSettingsMonitor.terminatedBundleIdentifier(from:),
            cachesRunningState: true
        )
    }

    init(
        workspaceNotificationCenter: NotificationCenter,
        isRunningProvider: @escaping @Sendable () -> Bool,
        extractBundleIdentifier: @escaping @Sendable (Notification) -> String? =
            LiveSystemSettingsMonitor.terminatedBundleIdentifier(from:),
        cachesRunningState: Bool = false
    ) {
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.isRunningProvider = isRunningProvider
        self.extractBundleIdentifier = extractBundleIdentifier
        if cachesRunningState {
            let stateLock = OSAllocatedUnfairLock(uncheckedState: CachedRunningState(isRunning: false))
            self.cachedRunningState = stateLock
            let extract = extractBundleIdentifier
            let launchObserver = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: nil
            ) { notification in
                guard extract(notification) == LiveSystemSettingsMonitor.systemSettingsBundleIdentifier else {
                    return
                }
                stateLock.withLockUnchecked { state in
                    state.isRunning = true
                    state.hasEventUpdate = true
                }
            }
            let terminateObserver = workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { notification in
                guard extract(notification) == LiveSystemSettingsMonitor.systemSettingsBundleIdentifier else {
                    return
                }
                stateLock.withLockUnchecked { state in
                    state.isRunning = false
                    state.hasEventUpdate = true
                }
            }
            let initialRunning = isRunningProvider()
            stateLock.withLockUnchecked { state in
                state.launchObserver = launchObserver
                state.terminateObserver = terminateObserver
                if !state.hasEventUpdate {
                    state.isRunning = initialRunning
                }
            }
        } else {
            self.cachedRunningState = nil
        }
    }

    deinit {
        if let cachedRunningState {
            let observers = cachedRunningState.withLockUnchecked { state -> [(any NSObjectProtocol)?] in
                let existing: [(any NSObjectProtocol)?] = [state.launchObserver, state.terminateObserver]
                state.launchObserver = nil
                state.terminateObserver = nil
                return existing
            }
            for case let observer? in observers {
                workspaceNotificationCenter.removeObserver(observer)
            }
        }
        let remaining = subscriptions.withLock { state -> [Subscription] in
            let values = Array(state.values)
            state.removeAll()
            return values
        }
        for subscription in remaining {
            subscription.cancel()
        }
    }

    var activeSubscriptionCount: Int {
        subscriptions.withLock { $0.count }
    }

    public var isSystemSettingsRunning: Bool {
        if let cachedRunningState {
            return cachedRunningState.withLockUnchecked { $0.isRunning }
        }
        return isRunningProvider()
    }

    public var systemSettingsTerminations: AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: Void.self,
            bufferingPolicy: .unbounded
        )
        let subscription = Subscription(
            continuation: continuation,
            notificationCenter: workspaceNotificationCenter,
            extractBundleIdentifier: extractBundleIdentifier
        )
        subscriptions.withLock { $0[id] = subscription }
        continuation.onTermination = { [weak self] _ in
            self?.cancelSubscription(id: id)
        }
        subscription.start()
        return stream
    }

    static func terminatedBundleIdentifier(from notification: Notification) -> String? {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        return app?.bundleIdentifier
    }

    private func cancelSubscription(id: UUID) {
        let subscription = subscriptions.withLock { $0.removeValue(forKey: id) }
        subscription?.cancel()
    }
}
