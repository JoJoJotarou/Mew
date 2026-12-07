import os

/// A clock that moves only when the test ends a sleep. `sleeps` hands out each sleep as it
/// starts, so a test awaits the next one, checks how long it asked for, and ends it.
final class TestClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// One call to `sleep`, which returns when `end()` is called and throws when its task is
    /// cancelled first.
    final class Sleep: Sendable {
        let duration: Duration
        private let clock: TestClock
        private let state = OSAllocatedUnfairLock<State>(initialState: .waiting)

        private enum State {
            case waiting
            case suspended(CheckedContinuation<Void, any Error>)
            case cancelled
            case ended
        }

        fileprivate init(duration: Duration, clock: TestClock) {
            self.duration = duration
            self.clock = clock
        }

        func end() {
            let result = state.withLock {
                state -> (advance: Bool, continuation: CheckedContinuation<Void, any Error>?) in
                switch state {
                case .waiting:
                    state = .ended
                    return (true, nil)
                case .suspended(let continuation):
                    state = .ended
                    return (true, continuation)
                case .cancelled, .ended:
                    return (false, nil)
                }
            }
            if result.advance {
                clock.elapsed.withLock { $0 += duration }
            }
            result.continuation?.resume()
        }

        fileprivate func suspend(_ continuation: CheckedContinuation<Void, any Error>) {
            // `end()` or a cancellation can come before the sleep suspends.
            let outcome = state.withLock { state -> Result<Void, any Error>? in
                switch state {
                case .waiting:
                    state = .suspended(continuation)
                    return nil
                case .cancelled: return .failure(CancellationError())
                case .ended: return .success(())
                case .suspended: preconditionFailure("a sleep suspends once")
                }
            }
            if let outcome { continuation.resume(with: outcome) }
        }

        fileprivate func cancel() {
            let continuation = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                switch state {
                case .waiting:
                    state = .cancelled
                    return nil
                case .suspended(let continuation):
                    state = .cancelled
                    return continuation
                case .cancelled, .ended:
                    return nil
                }
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    let sleeps: AsyncStream<Sleep>
    private let started: AsyncStream<Sleep>.Continuation
    private let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)

    init() {
        (sleeps, started) = AsyncStream.makeStream(of: Sleep.self, bufferingPolicy: .unbounded)
    }

    var now: Instant { Instant(offset: elapsed.withLock { $0 }) }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let sleep = Sleep(duration: now.duration(to: deadline), clock: self)
        started.yield(sleep)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleep.suspend($0) }
        } onCancel: {
            sleep.cancel()
        }
    }
}
