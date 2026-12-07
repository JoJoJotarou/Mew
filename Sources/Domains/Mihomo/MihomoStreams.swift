/// The core's external controller, over WebSocket: the endpoints that keep sending.
public protocol MihomoStreams: Sendable {
    /// `/traffic`: a sample every second.
    func traffic() -> MihomoStream<TrafficSample>

    /// `/memory`: a sample every second.
    func memory() -> MihomoStream<MemorySample>

    /// `/connections?interval=<milliseconds>`: a snapshot every `interval`; shorter values are
    /// clamped to a millisecond. The core's own default is a second.
    func connections(interval: Duration) -> MihomoStream<ConnectionSnapshot>

    /// `/logs?level=…`: the core's log lines at `level` and above, from the moment the
    /// connection opens; the core keeps no history for a new subscriber.
    func logs(level: LogMessage.Level) -> MihomoStream<LogMessage>
}

/// What one of the core's streams hands its consumer.
public enum MihomoStreamEvent<Message: Sendable>: Sendable {
    case message(Message)
    /// The connection dropped, or an attempt to open one failed, for this reason. The stream
    /// tries again on its own after a backoff and reports every failed attempt the same way;
    /// the next `.message` means it is back.
    case disconnected(MihomoError)
}

extension MihomoStreamEvent: Equatable where Message: Equatable {}

/// One of the core's WebSocket streams. Nothing connects until someone iterates it, and every
/// iteration opens its own connection, which closes when the iteration stops: the loop ends
/// or its task is cancelled.
///
/// A connection that drops or cannot be opened becomes a `.disconnected` event and is opened
/// again after a `ReconnectBackoff` wait, for as long as the iteration lasts. The stream throws
/// only a `MihomoError` that another attempt cannot fix, and ends with it: `.unauthorized`
/// (the core runs with another secret), `.rejected` (the core refused the request) or
/// `.malformed` (a message this Mew cannot decode). Otherwise it never ends on its own.
public struct MihomoStream<Message: Sendable>: AsyncSequence, Sendable {
    public typealias Element = MihomoStreamEvent<Message>

    private let clock: any Clock<Duration>
    private let connect: @Sendable () -> AsyncThrowingStream<Message, any Error>

    /// `connect` opens one connection: its messages until it drops, ending by throwing the
    /// `MihomoError` that says why, or by finishing when the core closed it. Ending the
    /// returned stream early (its consumer's termination) must close the connection.
    /// `clock` times the waits between attempts.
    public init(
        clock: any Clock<Duration>, connect: @escaping @Sendable () -> AsyncThrowingStream<Message, any Error>
    ) {
        self.clock = clock
        self.connect = connect
    }

    public func makeAsyncIterator() -> AsyncThrowingStream<Element, any Error>.Iterator {
        // Do not retain the returned stream: discarding it here ensures dropping the iterator
        // triggers `onTermination` and closes the socket promptly.
        Self.run(clock: clock, connect: connect).makeAsyncIterator()
    }

    private static var bufferLimit: Int { 64 }

    private static func run(
        clock: any Clock<Duration>, connect: @escaping @Sendable () -> AsyncThrowingStream<Message, any Error>
    ) -> AsyncThrowingStream<Element, any Error> {
        let (events, continuation) = AsyncThrowingStream.makeStream(
            of: Element.self, bufferingPolicy: .bufferingNewest(bufferLimit))
        let task = Task {
            var backoff = ReconnectBackoff()
            while !Task.isCancelled {
                let reason: MihomoError
                do {
                    var connected = false
                    for try await message in connect() {
                        if !connected {
                            connected = true
                            backoff.reset()
                        }
                        continuation.yield(.message(message))
                    }
                    reason = .unreachable("the core closed the stream")
                } catch let error as MihomoError {
                    reason = error
                } catch {
                    reason = .unreachable(String(describing: error))
                }
                // Ending the iteration cancels this task, which also ends the connection.
                if Task.isCancelled { break }
                switch reason {
                case .unauthorized, .rejected, .malformed:
                    continuation.finish(throwing: reason)
                    return
                case .unreachable, .timedOut, .cancelled:
                    continuation.yield(.disconnected(reason))
                }
                do {
                    try await clock.sleep(for: backoff.next())
                } catch {
                    break
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return events
    }
}

/// The waits between attempts to reopen a stream: half a second, then twice the last one, at
/// most five seconds. A connection that delivers a message starts the series over.
public struct ReconnectBackoff: Equatable, Sendable {
    public static let first: Duration = .milliseconds(500)
    public static let limit: Duration = .seconds(5)

    private var upcoming = first

    public init() {}

    /// The wait before the next attempt.
    public mutating func next() -> Duration {
        defer { upcoming = min(upcoming * 2, Self.limit) }
        return upcoming
    }

    public mutating func reset() {
        upcoming = Self.first
    }
}
