import Dispatch
import Foundation
import Runtime
import SystemConfiguration
import os

/// Strictly read-only `SCDynamicStore` observer watching `State:/Network/Global/Proxies`.
public final class LiveSystemProxyMonitor: SystemProxyMonitor {
    public static let globalProxiesKey = "State:/Network/Global/Proxies"

    private let storeName: String
    private let queue: DispatchQueue
    private let subscriptions = OSAllocatedUnfairLock(uncheckedState: [UUID: Subscription]())

    public init(
        storeName: String = "io.github.jojojotarou.mew.system-proxy-monitor",
        queue: DispatchQueue = DispatchQueue(
            label: "io.github.jojojotarou.mew.system-proxy-monitor",
            qos: .utility
        )
    ) {
        self.storeName = storeName
        self.queue = queue
    }

    deinit {
        let active = subscriptions.withLockUnchecked { current -> [Subscription] in
            let all = Array(current.values)
            current.removeAll()
            return all
        }
        for subscription in active {
            subscription.cancel()
        }
    }

    public func currentSnapshot() -> SystemProxySnapshot? {
        guard let raw = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
            return nil
        }
        return Self.parseProxiesDictionary(raw)
    }

    public var changes: AsyncStream<SystemProxySnapshot?> {
        AsyncStream { continuation in
            let id = UUID()
            let initialSnapshot = currentSnapshot()
            let target = CallbackTarget(continuation: continuation, initialSnapshot: initialSnapshot)

            guard let store = makeReadOnlyStore(target: target) else {
                Log.runtime.error("Failed to create read-only SCDynamicStore for system proxy monitor")
                continuation.finish()
                return
            }

            let keys = [Self.globalProxiesKey as CFString] as CFArray
            guard SCDynamicStoreSetNotificationKeys(store, keys, nil) else {
                Log.runtime.error("Failed to register SCDynamicStore proxy notification keys")
                continuation.finish()
                return
            }

            guard SCDynamicStoreSetDispatchQueue(store, queue) else {
                Log.runtime.error("Failed to attach SCDynamicStore to monitor dispatch queue")
                SCDynamicStoreSetNotificationKeys(store, nil, nil)
                continuation.finish()
                return
            }

            let subscription = Subscription(store: store, target: target)
            subscriptions.withLockUnchecked { current in
                current[id] = subscription
            }

            continuation.onTermination = { [weak self] _ in
                if let self {
                    let removed = self.subscriptions.withLockUnchecked { current in
                        current.removeValue(forKey: id)
                    }
                    removed?.cancel()
                } else {
                    subscription.cancel()
                }
            }
        }
    }

    /// Parses a `State:/Network/Global/Proxies` or `SCDynamicStoreCopyProxies` dictionary into a `SystemProxySnapshot`.
    public static func parseProxiesDictionary(_ dictionary: [String: Any]) -> SystemProxySnapshot {
        SystemProxySnapshot(
            httpEnabled: parseBool(dictionary[kSCPropNetProxiesHTTPEnable as String]),
            httpHost: parseHost(dictionary[kSCPropNetProxiesHTTPProxy as String]),
            httpPort: parsePort(dictionary[kSCPropNetProxiesHTTPPort as String]),
            httpsEnabled: parseBool(dictionary[kSCPropNetProxiesHTTPSEnable as String]),
            httpsHost: parseHost(dictionary[kSCPropNetProxiesHTTPSProxy as String]),
            httpsPort: parsePort(dictionary[kSCPropNetProxiesHTTPSPort as String]),
            socksEnabled: parseBool(dictionary[kSCPropNetProxiesSOCKSEnable as String]),
            socksHost: parseHost(dictionary[kSCPropNetProxiesSOCKSProxy as String]),
            socksPort: parsePort(dictionary[kSCPropNetProxiesSOCKSPort as String]),
            bypassDomains: parseBypassDomains(dictionary[kSCPropNetProxiesExceptionsList as String]),
            autoConfigEnabled: parseBool(dictionary[kSCPropNetProxiesProxyAutoConfigEnable as String]),
            autoDiscoveryEnabled: parseBool(dictionary[kSCPropNetProxiesProxyAutoDiscoveryEnable as String])
        )
    }

    private func makeReadOnlyStore(target: CallbackTarget) -> SCDynamicStore? {
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { pointer in
                let retained = Unmanaged<CallbackTarget>.fromOpaque(pointer).retain()
                return UnsafeRawPointer(retained.toOpaque())
            },
            release: { pointer in
                Unmanaged<CallbackTarget>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )

        let callback: SCDynamicStoreCallBack = { store, _, info in
            guard let info else { return }
            let target = Unmanaged<CallbackTarget>.fromOpaque(info).takeUnretainedValue()
            target.handleNotification(store: store)
        }

        return SCDynamicStoreCreate(nil, storeName as CFString, callback, &context)
    }

    private static func parseBool(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let bool = value as? Bool {
            return bool
        }
        if let int = value as? Int {
            return int != 0
        }
        if let number = value as? NSNumber {
            return number.intValue != 0
        }
        return false
    }

    private static func parseHost(_ value: Any?) -> String? {
        guard let host = value as? String else { return nil }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parsePort(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if value is Bool {
            return nil
        }
        let parsed: Int
        if let int = value as? Int {
            parsed = int
        } else if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return nil
            }
            parsed = number.intValue
        } else {
            return nil
        }
        return (1...65535).contains(parsed) ? parsed : nil
    }

    private static func parseBypassDomains(_ value: Any?) -> [String] {
        if let strings = value as? [String] {
            return strings
        }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? String }
        }
        return []
    }
}

private final class CallbackTarget: Sendable {
    private struct State: Sendable {
        var continuation: AsyncStream<SystemProxySnapshot?>.Continuation?
        var lastSnapshot: SystemProxySnapshot?
        var hasLastSnapshot: Bool
    }

    private let state: OSAllocatedUnfairLock<State>

    init(
        continuation: AsyncStream<SystemProxySnapshot?>.Continuation,
        initialSnapshot: SystemProxySnapshot?
    ) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                continuation: continuation,
                lastSnapshot: initialSnapshot,
                hasLastSnapshot: true
            )
        )
    }

    func handleNotification(store: SCDynamicStore) {
        let raw = SCDynamicStoreCopyProxies(store) as? [String: Any]
        let snapshot = raw.map(LiveSystemProxyMonitor.parseProxiesDictionary)
        let continuationToYield = state.withLock { current -> AsyncStream<SystemProxySnapshot?>.Continuation? in
            guard let continuation = current.continuation else { return nil }
            if current.hasLastSnapshot && current.lastSnapshot == snapshot {
                return nil
            }
            current.lastSnapshot = snapshot
            current.hasLastSnapshot = true
            return continuation
        }
        continuationToYield?.yield(snapshot)
    }

    func finish() {
        let continuation = state.withLock { current -> AsyncStream<SystemProxySnapshot?>.Continuation? in
            let existing = current.continuation
            current.continuation = nil
            return existing
        }
        continuation?.finish()
    }
}

private final class Subscription: Sendable {
    private struct StoreHolder {
        var store: SCDynamicStore?
        var isClosed = false
    }

    private let holder: OSAllocatedUnfairLock<StoreHolder>
    private let target: CallbackTarget

    init(store: SCDynamicStore, target: CallbackTarget) {
        self.holder = OSAllocatedUnfairLock(uncheckedState: StoreHolder(store: store))
        self.target = target
    }

    func cancel() {
        let storeToTearDown = holder.withLockUnchecked { current -> SCDynamicStore? in
            guard !current.isClosed else { return nil }
            current.isClosed = true
            let existing = current.store
            current.store = nil
            return existing
        }
        if let store = storeToTearDown {
            SCDynamicStoreSetNotificationKeys(store, nil, nil)
            SCDynamicStoreSetDispatchQueue(store, nil)
        }
        target.finish()
    }
}
