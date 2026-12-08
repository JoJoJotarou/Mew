import AppKit
import Dispatch
import Foundation
import Network
import Platform
import os

/// Read-only observer for macOS sleep/wake notifications and `NWPathMonitor` network transitions.
public final class LiveSystemLifecycleMonitor: SystemLifecycleMonitor, Sendable {
    private final class Subscription: Sendable {
        private struct State {
            var monitor: NWPathMonitor?
            var observers: [any NSObjectProtocol] = []
            var previousPathState: NetworkPathState?
            var isCancelled = false
        }

        private let continuation: AsyncStream<SystemLifecycleEvent>.Continuation
        private let notificationCenter: NotificationCenter
        private let queue: DispatchQueue
        private let enablePathMonitor: Bool
        // `NWPathMonitor` and `NSObjectProtocol` tokens are non-Sendable; all mutations and
        // reads are strictly serialized through this lock.
        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        init(
            continuation: AsyncStream<SystemLifecycleEvent>.Continuation,
            notificationCenter: NotificationCenter,
            queue: DispatchQueue,
            enablePathMonitor: Bool
        ) {
            self.continuation = continuation
            self.notificationCenter = notificationCenter
            self.queue = queue
            self.enablePathMonitor = enablePathMonitor
        }

        func start() {
            let willSleep = notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.yieldIfActive(.willSleep)
            }
            let didWake = notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.yieldIfActive(.didWake)
            }

            let monitor: NWPathMonitor? = enablePathMonitor ? NWPathMonitor() : nil
            if let monitor {
                monitor.pathUpdateHandler = { [weak self] path in
                    self?.handlePathUpdate(path)
                }
            }

            let shouldStart = state.withLockUnchecked { state -> Bool in
                guard !state.isCancelled else { return false }
                state.observers = [willSleep, didWake]
                state.monitor = monitor
                return true
            }

            if shouldStart {
                monitor?.start(queue: queue)
            } else {
                notificationCenter.removeObserver(willSleep)
                notificationCenter.removeObserver(didWake)
                monitor?.cancel()
            }
        }

        func cancel() {
            let resources = state.withLockUnchecked {
                state -> (monitor: NWPathMonitor?, observers: [any NSObjectProtocol])? in
                guard !state.isCancelled else { return nil }
                state.isCancelled = true
                let monitor = state.monitor
                let observers = state.observers
                state.monitor = nil
                state.observers = []
                return (monitor, observers)
            }
            guard let resources else { return }
            resources.monitor?.cancel()
            for observer in resources.observers {
                notificationCenter.removeObserver(observer)
            }
            continuation.finish()
        }

        private func yieldIfActive(_ event: SystemLifecycleEvent) {
            let isCancelled = state.withLockUnchecked { $0.isCancelled }
            guard !isCancelled else { return }
            continuation.yield(event)
        }

        private func handlePathUpdate(_ path: NWPath) {
            let current = LiveSystemLifecycleMonitor.pathState(from: path)
            let shouldEmit = state.withLockUnchecked { state -> Bool in
                guard !state.isCancelled else { return false }
                let emit = LiveSystemLifecycleMonitor.shouldEmitNetworkChange(
                    previous: state.previousPathState,
                    current: current
                )
                state.previousPathState = current
                return emit
            }
            if shouldEmit {
                continuation.yield(.networkChanged(isSatisfied: current.isSatisfied))
            }
        }
    }

    private let workspaceNotificationCenter: NotificationCenter
    private let enablePathMonitor: Bool
    private let queue = DispatchQueue(label: "io.mew.platform.lifecycle-monitor")
    private let subscriptions = OSAllocatedUnfairLock<[UUID: Subscription]>(initialState: [:])

    public convenience init() {
        self.init(
            workspaceNotificationCenter: NSWorkspace.shared.notificationCenter,
            enablePathMonitor: true
        )
    }

    init(
        workspaceNotificationCenter: NotificationCenter,
        enablePathMonitor: Bool
    ) {
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.enablePathMonitor = enablePathMonitor
    }

    deinit {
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

    public var events: AsyncStream<SystemLifecycleEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SystemLifecycleEvent.self,
            bufferingPolicy: .unbounded
        )
        let subscription = Subscription(
            continuation: continuation,
            notificationCenter: workspaceNotificationCenter,
            queue: queue,
            enablePathMonitor: enablePathMonitor
        )
        subscriptions.withLock { $0[id] = subscription }
        continuation.onTermination = { [weak self] _ in
            self?.cancelSubscription(id: id)
        }
        subscription.start()
        return stream
    }

    /// Suppresses the initial `NWPathMonitor` snapshot (`previous == nil`) and only emits
    /// when reachability or the active interface signature actually changes.
    static func shouldEmitNetworkChange(
        previous: NetworkPathState?,
        current: NetworkPathState
    ) -> Bool {
        guard let previous else { return false }
        return previous != current
    }

    static func interfaceSignature(for interfaces: [(name: String, typeLabel: String)]) -> String {
        interfaces
            .map { "\($0.name):\($0.typeLabel)" }
            .sorted()
            .joined(separator: ",")
    }

    static func pathState(from path: NWPath) -> NetworkPathState {
        let signature = interfaceSignature(
            for: path.availableInterfaces.map { (name: $0.name, typeLabel: interfaceTypeLabel($0.type)) }
        )
        return NetworkPathState(
            isSatisfied: path.status == .satisfied,
            interfaceSignature: signature
        )
    }

    private static func interfaceTypeLabel(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .other: "other"
        case .wifi: "wifi"
        case .cellular: "cellular"
        case .wiredEthernet: "wiredEthernet"
        case .loopback: "loopback"
        @unknown default: "unknown"
        }
    }

    private func cancelSubscription(id: UUID) {
        let subscription = subscriptions.withLock { $0.removeValue(forKey: id) }
        subscription?.cancel()
    }
}
