#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `SystemLifecycleMonitor` double for unit tests and previews.
    public final class MockSystemLifecycleMonitor: SystemLifecycleMonitor, Sendable {
        private struct State: Sendable {
            var continuations: [UUID: AsyncStream<SystemLifecycleEvent>.Continuation] = [:]
            var totalSubscriptionCount = 0
            var cancellationCount = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        public init() {}

        public var subscriberCount: Int {
            state.withLock { $0.continuations.count }
        }

        public var totalSubscriptionCount: Int {
            state.withLock { $0.totalSubscriptionCount }
        }

        public var cancellationCount: Int {
            state.withLock { $0.cancellationCount }
        }

        public var events: AsyncStream<SystemLifecycleEvent> {
            let id = UUID()
            let (stream, continuation) = AsyncStream.makeStream(
                of: SystemLifecycleEvent.self,
                bufferingPolicy: .unbounded
            )
            state.withLock { state in
                state.totalSubscriptionCount += 1
                state.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(id: id)
            }
            return stream
        }

        public func emit(_ event: SystemLifecycleEvent) {
            let active = state.withLock { Array($0.continuations.values) }
            for continuation in active {
                continuation.yield(event)
            }
        }

        public func finish() {
            let active = state.withLock { state -> [AsyncStream<SystemLifecycleEvent>.Continuation] in
                let values = Array(state.continuations.values)
                state.continuations.removeAll()
                return values
            }
            for continuation in active {
                continuation.finish()
            }
        }

        private func removeContinuation(id: UUID) {
            state.withLock { state in
                if state.continuations.removeValue(forKey: id) != nil {
                    state.cancellationCount += 1
                }
            }
        }
    }
#endif
