#if DEBUG
    import Foundation
    import os

    /// Passive test clock whose `sleep` suspends until cancelled without touching the system clock.
    public final class MockClock: Clock, Sendable {
        public struct Instant: InstantProtocol {
            public let offset: Duration

            public init(offset: Duration = .zero) {
                self.offset = offset
            }

            public func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
            public func duration(to other: Instant) -> Duration { other.offset - offset }
            public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
        }

        private final class Waiter: Sendable {
            private enum State {
                case waiting
                case suspended(CheckedContinuation<Void, any Error>)
                case cancelled
            }

            private let state = OSAllocatedUnfairLock<State>(initialState: .waiting)

            func suspend(_ continuation: CheckedContinuation<Void, any Error>) {
                let cancelled = state.withLock { state in
                    switch state {
                    case .waiting:
                        state = .suspended(continuation)
                        return false
                    case .cancelled:
                        return true
                    case .suspended:
                        preconditionFailure("MockClock waiter suspended twice")
                    }
                }
                if cancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }

            func cancel() {
                let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                    switch state {
                    case .waiting:
                        state = .cancelled
                        return nil
                    case .suspended(let continuation):
                        state = .cancelled
                        return continuation
                    case .cancelled:
                        return nil
                    }
                }
                continuation?.resume(throwing: CancellationError())
            }
        }

        public init() {}

        public var now: Instant { Instant(offset: .zero) }
        public var minimumResolution: Duration { .zero }

        public func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            let waiter = Waiter()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiter.suspend($0) }
            } onCancel: {
                waiter.cancel()
            }
        }
    }
#endif
