#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `SystemSettingsMonitor` double for unit tests and previews.
    public final class MockSystemSettingsMonitor: SystemSettingsMonitor, Sendable {
        private struct Waiter: Sendable {
            let target: Int
            let continuation: CheckedContinuation<Bool, Never>
        }

        private struct State: Sendable {
            var isRunning: Bool
            var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]
            var totalSubscriptionCount = 0
            var cancellationCount = 0
            var cancellationWaiters: [UUID: Waiter] = [:]
            var cancelledWaiterIDs: Set<UUID> = []
        }

        private let state: OSAllocatedUnfairLock<State>

        public init(isRunning: Bool = false) {
            self.state = OSAllocatedUnfairLock(initialState: State(isRunning: isRunning))
        }

        public var isSystemSettingsRunning: Bool {
            get { state.withLock { $0.isRunning } }
            set { state.withLock { $0.isRunning = newValue } }
        }

        public var subscriberCount: Int {
            state.withLock { $0.continuations.count }
        }

        public var totalSubscriptionCount: Int {
            state.withLock { $0.totalSubscriptionCount }
        }

        public var cancellationCount: Int {
            state.withLock { $0.cancellationCount }
        }

        public var systemSettingsTerminations: AsyncStream<Void> {
            let id = UUID()
            let (stream, continuation) = AsyncStream.makeStream(
                of: Void.self,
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

        /// Simulates the user closing System Settings (`isSystemSettingsRunning = false` + yields termination).
        public func simulateTermination() {
            let active = state.withLock { state -> [AsyncStream<Void>.Continuation] in
                state.isRunning = false
                return Array(state.continuations.values)
            }
            for continuation in active {
                continuation.yield(())
            }
        }

        public func finish() {
            let active = state.withLock { state -> [AsyncStream<Void>.Continuation] in
                let values = Array(state.continuations.values)
                state.continuations.removeAll()
                return values
            }
            for continuation in active {
                continuation.finish()
            }
        }

        /// Suspends until `cancellationCount` reaches `target`, or returns `false` if cancelled.
        public func waitForCancellation(count target: Int = 1) async -> Bool {
            let waiterID = UUID()
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let immediate: Bool? = state.withLock { state in
                        if state.cancellationCount >= target {
                            return true
                        }
                        if state.cancelledWaiterIDs.remove(waiterID) != nil || Task.isCancelled {
                            return false
                        }
                        state.cancellationWaiters[waiterID] = Waiter(
                            target: target,
                            continuation: continuation
                        )
                        return nil
                    }
                    if let immediate {
                        continuation.resume(returning: immediate)
                    }
                }
            } onCancel: {
                let pending: CheckedContinuation<Bool, Never>? = state.withLock { state in
                    if let waiter = state.cancellationWaiters.removeValue(forKey: waiterID) {
                        return waiter.continuation
                    }
                    state.cancelledWaiterIDs.insert(waiterID)
                    return nil
                }
                pending?.resume(returning: false)
            }
            state.withLock { _ = $0.cancelledWaiterIDs.remove(waiterID) }
            return result
        }

        private func removeContinuation(id: UUID) {
            let ready: [CheckedContinuation<Bool, Never>] = state.withLock { state in
                guard state.continuations.removeValue(forKey: id) != nil else { return [] }
                state.cancellationCount += 1
                let readyIDs = state.cancellationWaiters.compactMap { waiterID, waiter in
                    state.cancellationCount >= waiter.target ? waiterID : nil
                }
                return readyIDs.compactMap {
                    state.cancellationWaiters.removeValue(forKey: $0)?.continuation
                }
            }
            for continuation in ready {
                continuation.resume(returning: true)
            }
        }
    }
#endif
