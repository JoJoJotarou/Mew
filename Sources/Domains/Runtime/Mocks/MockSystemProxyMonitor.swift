#if DEBUG
    import Foundation
    import os

    /// Thread-safe in-memory `SystemProxyMonitor` double for unit tests and previews.
    public final class MockSystemProxyMonitor: SystemProxyMonitor {
        private struct State: Sendable {
            var snapshot: SystemProxySnapshot?
            var subscribers: [UUID: AsyncStream<SystemProxySnapshot?>.Continuation] = [:]
            var isFinished = false
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(initialSnapshot: SystemProxySnapshot? = nil) {
            self.state = OSAllocatedUnfairLock(initialState: State(snapshot: initialSnapshot))
        }

        deinit {
            finish()
        }

        public var snapshot: SystemProxySnapshot? {
            get { state.withLock { $0.snapshot } }
            set { state.withLock { $0.snapshot = newValue } }
        }

        public var subscriberCount: Int {
            state.withLock { $0.subscribers.count }
        }

        public func currentSnapshot() -> SystemProxySnapshot? {
            state.withLock { $0.snapshot }
        }

        public var changes: AsyncStream<SystemProxySnapshot?> {
            AsyncStream { continuation in
                let id = UUID()
                let shouldFinishImmediately = state.withLock { current -> Bool in
                    if current.isFinished {
                        return true
                    }
                    current.subscribers[id] = continuation
                    return false
                }
                if shouldFinishImmediately {
                    continuation.finish()
                    return
                }
                continuation.onTermination = { [weak self] _ in
                    self?.removeSubscriber(id)
                }
            }
        }

        public func emit(_ snapshot: SystemProxySnapshot?) {
            let continuations = state.withLock { current -> [AsyncStream<SystemProxySnapshot?>.Continuation] in
                current.snapshot = snapshot
                guard !current.isFinished else { return [] }
                return Array(current.subscribers.values)
            }
            for continuation in continuations {
                continuation.yield(snapshot)
            }
        }

        public func finish() {
            let continuations = state.withLock { current -> [AsyncStream<SystemProxySnapshot?>.Continuation] in
                current.isFinished = true
                let active = Array(current.subscribers.values)
                current.subscribers.removeAll()
                return active
            }
            for continuation in continuations {
                continuation.finish()
            }
        }

        private func removeSubscriber(_ id: UUID) {
            state.withLock { current in
                _ = current.subscribers.removeValue(forKey: id)
            }
        }
    }
#endif
