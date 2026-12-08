#if DEBUG
    import Foundation
    import os

    /// Controllable in-memory `MihomoStreams` double for unit tests and SwiftUI previews.
    public final class MockMihomoStreams: MihomoStreams, Sendable {
        public enum LifecycleEvent: Hashable, Sendable {
            case openedTraffic
            case closedTraffic
            case openedConnections(Duration)
            case closedConnections
            case openedLogs(LogMessage.Level)
            case closedLogs(LogMessage.Level)
        }

        private struct State: Sendable {
            var trafficContinuations: [UUID: AsyncThrowingStream<TrafficSample, any Error>.Continuation] = [:]
            var connectionsContinuations: [UUID: AsyncThrowingStream<ConnectionSnapshot, any Error>.Continuation] = [:]
            var logContinuations:
                [UUID: (level: LogMessage.Level, continuation: AsyncThrowingStream<LogMessage, any Error>.Continuation)] =
                    [:]

            var trafficOpenCount = 0
            var trafficCloseCount = 0
            var connectionsOpenCount = 0
            var connectionsCloseCount = 0
            var logsOpenCount = 0
            var logsCloseCount = 0
        }

        private let clock: any Clock<Duration>
        private let state = OSAllocatedUnfairLock(initialState: State())
        public let lifecycleEvents: AsyncStream<LifecycleEvent>
        private let lifecycleContinuation: AsyncStream<LifecycleEvent>.Continuation

        /// `clock` times reconnect waits inside `MihomoStream`. When nil, reconnect waits
        /// suspend quietly until cancelled without touching the system clock.
        public init(clock: (any Clock<Duration>)? = nil) {
            self.clock = clock ?? PassiveClock()
            (lifecycleEvents, lifecycleContinuation) = AsyncStream.makeStream(
                of: LifecycleEvent.self, bufferingPolicy: .unbounded)
        }

        public var trafficOpenCount: Int { state.withLock { $0.trafficOpenCount } }
        public var trafficCloseCount: Int { state.withLock { $0.trafficCloseCount } }
        public var activeTrafficCount: Int { state.withLock { $0.trafficContinuations.count } }

        public var connectionsOpenCount: Int { state.withLock { $0.connectionsOpenCount } }
        public var connectionsCloseCount: Int { state.withLock { $0.connectionsCloseCount } }
        public var activeConnectionsCount: Int { state.withLock { $0.connectionsContinuations.count } }

        public var logsOpenCount: Int { state.withLock { $0.logsOpenCount } }
        public var logsCloseCount: Int { state.withLock { $0.logsCloseCount } }
        public var activeLogCount: Int { state.withLock { $0.logContinuations.count } }

        public func traffic() -> MihomoStream<TrafficSample> {
            MihomoStream(clock: clock) { [weak self] in
                guard let self else { return AsyncThrowingStream { $0.finish() } }
                return self.openTrafficStream()
            }
        }

        public func memory() -> MihomoStream<MemorySample> {
            MihomoStream(clock: clock) {
                AsyncThrowingStream { _ in }
            }
        }

        public func connections(interval: Duration) -> MihomoStream<ConnectionSnapshot> {
            MihomoStream(clock: clock) { [weak self] in
                guard let self else { return AsyncThrowingStream { $0.finish() } }
                return self.openConnectionsStream(interval: interval)
            }
        }

        public func logs(level: LogMessage.Level) -> MihomoStream<LogMessage> {
            MihomoStream(clock: clock) { [weak self] in
                guard let self else { return AsyncThrowingStream { $0.finish() } }
                return self.openLogsStream(level: level)
            }
        }

        public func sendTraffic(_ sample: TrafficSample) {
            let continuations = state.withLock { Array($0.trafficContinuations.values) }
            for continuation in continuations {
                continuation.yield(sample)
            }
        }

        public func failTraffic(_ error: MihomoError) {
            let continuations = state.withLock {
                state -> [AsyncThrowingStream<TrafficSample, any Error>.Continuation] in
                let values = Array(state.trafficContinuations.values)
                state.trafficContinuations.removeAll()
                return values
            }
            for continuation in continuations {
                continuation.finish(throwing: error)
            }
        }

        public func finishTraffic() {
            let continuations = state.withLock {
                state -> [AsyncThrowingStream<TrafficSample, any Error>.Continuation] in
                let values = Array(state.trafficContinuations.values)
                state.trafficContinuations.removeAll()
                return values
            }
            for continuation in continuations {
                continuation.finish()
            }
        }

        public func sendConnections(_ snapshot: ConnectionSnapshot) {
            let continuations = state.withLock { Array($0.connectionsContinuations.values) }
            for continuation in continuations {
                continuation.yield(snapshot)
            }
        }

        public func failConnections(_ error: MihomoError) {
            let continuations = state.withLock {
                state -> [AsyncThrowingStream<ConnectionSnapshot, any Error>.Continuation] in
                let values = Array(state.connectionsContinuations.values)
                state.connectionsContinuations.removeAll()
                return values
            }
            for continuation in continuations {
                continuation.finish(throwing: error)
            }
        }

        public func finishConnections() {
            let continuations = state.withLock {
                state -> [AsyncThrowingStream<ConnectionSnapshot, any Error>.Continuation] in
                let values = Array(state.connectionsContinuations.values)
                state.connectionsContinuations.removeAll()
                return values
            }
            for continuation in continuations {
                continuation.finish()
            }
        }

        /// Delivers `message` to every subscriber whose level includes `message.level`
        /// (mihomo streams lines at the subscribed level and above).
        public func sendLog(_ message: LogMessage) {
            let messageLevel = message.level
            let continuations = state.withLock { state in
                state.logContinuations.values.compactMap {
                    entry -> AsyncThrowingStream<LogMessage, any Error>.Continuation? in
                    guard entry.level.includes(messageLevel) else { return nil }
                    return entry.continuation
                }
            }
            for continuation in continuations {
                continuation.yield(message)
            }
        }

        public func failLogs(_ error: MihomoError, level: LogMessage.Level? = nil) {
            let continuations = state.withLock { state -> [AsyncThrowingStream<LogMessage, any Error>.Continuation] in
                var matched: [AsyncThrowingStream<LogMessage, any Error>.Continuation] = []
                for (id, entry) in state.logContinuations where level == nil || entry.level == level {
                    matched.append(entry.continuation)
                    state.logContinuations.removeValue(forKey: id)
                }
                return matched
            }
            for continuation in continuations {
                continuation.finish(throwing: error)
            }
        }

        private func openTrafficStream() -> AsyncThrowingStream<TrafficSample, any Error> {
            let id = UUID()
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: TrafficSample.self)
            state.withLock { state in
                state.trafficOpenCount += 1
                state.trafficContinuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.state.withLock { state in
                    state.trafficCloseCount += 1
                    state.trafficContinuations.removeValue(forKey: id)
                }
                self.lifecycleContinuation.yield(.closedTraffic)
            }
            lifecycleContinuation.yield(.openedTraffic)
            return stream
        }

        private func openConnectionsStream(interval: Duration) -> AsyncThrowingStream<ConnectionSnapshot, any Error> {
            let id = UUID()
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: ConnectionSnapshot.self)
            state.withLock { state in
                state.connectionsOpenCount += 1
                state.connectionsContinuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.state.withLock { state in
                    state.connectionsCloseCount += 1
                    state.connectionsContinuations.removeValue(forKey: id)
                }
                self.lifecycleContinuation.yield(.closedConnections)
            }
            lifecycleContinuation.yield(.openedConnections(interval))
            return stream
        }

        private func openLogsStream(level: LogMessage.Level) -> AsyncThrowingStream<LogMessage, any Error> {
            let id = UUID()
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: LogMessage.self)
            state.withLock { state in
                state.logsOpenCount += 1
                state.logContinuations[id] = (level, continuation)
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.state.withLock { state in
                    state.logsCloseCount += 1
                    state.logContinuations.removeValue(forKey: id)
                }
                self.lifecycleContinuation.yield(.closedLogs(level))
            }
            lifecycleContinuation.yield(.openedLogs(level))
            return stream
        }
    }

    /// A clock whose sleeps suspend quietly until cancelled, without touching the system clock.
    public final class PassiveClock: Clock, Sendable {
        public struct Instant: InstantProtocol {
            public let offset: Duration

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
                        preconditionFailure("PassiveClock waiter suspended twice")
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
