#if DEBUG
    import os

    /// A clock that moves only when a test calls `advance(by:)`. `waitForSleepers(_:)` lets a
    /// test wait until the code under test is asleep on it, so no test polls or sleeps.
    public final class MockClock: Clock, Sendable {
        public struct Instant: InstantProtocol {
            public let offset: Duration

            public init(offset: Duration = .zero) {
                self.offset = offset
            }

            public func advanced(by duration: Duration) -> Self {
                Self(offset: offset + duration)
            }

            public func duration(to other: Self) -> Duration {
                other.offset - offset
            }

            public static func < (lhs: Self, rhs: Self) -> Bool {
                lhs.offset < rhs.offset
            }
        }

        private struct Sleeper {
            let id: UInt64
            let deadline: Instant
            let continuation: CheckedContinuation<Void, any Error>
        }

        private struct State {
            var now = Instant()
            var nextID: UInt64 = 0
            var sleepers: [Sleeper] = []
            /// Sleeps cancelled before they registered; they throw as soon as they do.
            var cancelledIDs: Set<UInt64> = []
            /// Each waits until this many tasks are asleep.
            var sleeperWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        public init() {}

        public var now: Instant { state.withLock { $0.now } }
        public var minimumResolution: Duration { .zero }
        /// How many tasks are asleep on this clock right now.
        public var sleeperCount: Int { state.withLock { $0.sleepers.count } }

        public func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            let id = state.withLock { state in
                state.nextID += 1
                return state.nextID
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    enum Outcome {
                        case wake, cancel
                        case sleep([CheckedContinuation<Void, Never>])
                    }
                    let outcome: Outcome = state.withLock { state in
                        if state.cancelledIDs.remove(id) != nil { return .cancel }
                        if deadline <= state.now { return .wake }
                        state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                        let asleep = state.sleepers.count
                        let ready = state.sleeperWaiters.filter { $0.count <= asleep }.map(\.continuation)
                        state.sleeperWaiters.removeAll { $0.count <= asleep }
                        return .sleep(ready)
                    }
                    switch outcome {
                    case .wake: continuation.resume()
                    case .cancel: continuation.resume(throwing: CancellationError())
                    case .sleep(let waiters):
                        for waiter in waiters { waiter.resume() }
                    }
                }
            } onCancel: {
                let sleeper: Sleeper? = state.withLock { state in
                    guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
                        state.cancelledIDs.insert(id)
                        return nil
                    }
                    return state.sleepers.remove(at: index)
                }
                sleeper?.continuation.resume(throwing: CancellationError())
            }
        }

        /// Moves time forward and wakes every sleeper whose deadline has passed.
        public func advance(by duration: Duration) {
            let due: [Sleeper] = state.withLock { state in
                state.now = state.now.advanced(by: duration)
                let now = state.now
                let due = state.sleepers.filter { $0.deadline <= now }
                state.sleepers.removeAll { $0.deadline <= now }
                return due
            }
            for sleeper in due { sleeper.continuation.resume() }
        }

        /// Returns once at least `count` tasks are asleep on this clock.
        public func waitForSleepers(_ count: Int = 1) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let isAsleep = state.withLock { state in
                    if state.sleepers.count >= count { return true }
                    state.sleeperWaiters.append((count, continuation))
                    return false
                }
                if isAsleep { continuation.resume() }
            }
        }
    }
#endif
