import Mihomo
import Testing
import os

@Suite struct MihomoStreamTests {
    let clock = TestClock()
    let endpoint = FakeEndpoint()

    var stream: MihomoStream<Int> { MihomoStream(clock: clock, connect: endpoint.connect) }

    @Test func backoffDoublesFromHalfASecondUpToFive() {
        var backoff = ReconnectBackoff()
        let waits = (0..<7).map { _ in backoff.next() }
        #expect(
            waits == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5), .seconds(5), .seconds(5)])

        backoff.reset()
        #expect(backoff.next() == .milliseconds(500))
    }

    @Test func mapsUnexpectedErrorsToDisconnected() async throws {
        struct Boom: Error {}
        let stream = MihomoStream<Int>(clock: clock) {
            AsyncThrowingStream { continuation in
                continuation.finish(throwing: Boom())
            }
        }
        var events = stream.makeAsyncIterator()
        let event = try await events.next()
        guard case .disconnected(.unreachable) = event else {
            Issue.record("expected .disconnected(.unreachable), got \(String(describing: event))")
            return
        }
    }

    @Test func connectsOnlyOnceIterated() async throws {
        let stream = stream
        #expect(endpoint.opened == 0)

        var events = stream.makeAsyncIterator()
        var connections = endpoint.connections.makeAsyncIterator()
        let connection = try #require(await connections.next())
        connection.send(1)
        #expect(try await events.next() == .message(1))
        #expect(endpoint.opened == 1)
    }

    @Test func reportsEachFailedAttemptAndBacksOff() async throws {
        var events = stream.makeAsyncIterator()
        var connections = endpoint.connections.makeAsyncIterator()
        var sleeps = clock.sleeps.makeAsyncIterator()

        let expected: [Duration] = [
            .milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(5), .seconds(5),
        ]
        for wait in expected {
            let connection = try #require(await connections.next())
            connection.fail(.unreachable("refused"))
            #expect(try await events.next() == .disconnected(.unreachable("refused")))
            let sleep = try #require(await sleeps.next())
            #expect(sleep.duration == wait)
            sleep.end()
        }
        #expect(await connections.next() != nil)
        #expect(endpoint.opened == expected.count + 1)
    }

    /// A connection that opens and drops before any message does not count as back.
    @Test func aMessageStartsTheBackoffOver() async throws {
        var events = stream.makeAsyncIterator()
        var connections = endpoint.connections.makeAsyncIterator()
        var sleeps = clock.sleeps.makeAsyncIterator()

        for wait in [Duration.milliseconds(500), .seconds(1)] {
            try #require(await connections.next()).fail(.timedOut)
            #expect(try await events.next() == .disconnected(.timedOut))
            let sleep = try #require(await sleeps.next())
            #expect(sleep.duration == wait)
            sleep.end()
        }

        let back = try #require(await connections.next())
        back.send(7)
        back.send(8)
        #expect(try await events.next() == .message(7))
        #expect(try await events.next() == .message(8))
        back.finish()
        #expect(try await events.next() == .disconnected(.unreachable("the core closed the stream")))
        #expect(try #require(await sleeps.next()).duration == .milliseconds(500))
    }

    @Test(arguments: [
        MihomoError.unauthorized, .rejected(status: 400, message: nil), .malformed(endpoint: "WS /x", problem: "p"),
    ])
    func endsOnAnErrorRetryingCannotFix(_ expected: MihomoError) async throws {
        var events = stream.makeAsyncIterator()
        var connections = endpoint.connections.makeAsyncIterator()

        try #require(await connections.next()).fail(expected)
        do {
            let event = try await events.next()
            Issue.record("the stream went on with \(String(describing: event))")
        } catch {
            #expect(error as? MihomoError == expected)
        }
        #expect(endpoint.opened == 1)
    }

    @Test func leavingTheLoopClosesTheConnection() async throws {
        let stream = stream
        let consumer = Task {
            for try await event in stream where event == .message(1) { break }
        }
        var connections = endpoint.connections.makeAsyncIterator()
        let connection = try #require(await connections.next())
        connection.send(1)
        try await consumer.value
        #expect(await connection.ending() == .byStream)
    }

    @Test func cancellingTheConsumerClosesTheConnection() async throws {
        let stream = stream
        let (received, receiving) = AsyncStream.makeStream(of: Int.self)
        let consumer = Task {
            for try await case .message(let value) in stream { receiving.yield(value) }
        }
        var connections = endpoint.connections.makeAsyncIterator()
        let connection = try #require(await connections.next())
        connection.send(1)
        #expect(await received.first { _ in true } == 1)

        consumer.cancel()
        #expect(await connection.ending() == .byStream)
        try await consumer.value
    }

    @Test func cancellingDuringTheBackoffStopsReconnecting() async throws {
        let stream = stream
        let consumer = Task { for try await _ in stream {} }
        var connections = endpoint.connections.makeAsyncIterator()
        var sleeps = clock.sleeps.makeAsyncIterator()
        try #require(await connections.next()).fail(.unreachable("refused"))
        _ = try #require(await sleeps.next())

        consumer.cancel()
        try await consumer.value
        #expect(endpoint.opened == 1)
    }
}

/// Hands each connection a `MihomoStream` opens to the test, which decides what it sends and
/// how it ends.
final class FakeEndpoint: Sendable {
    enum Ending: Equatable, Sendable {
        /// The stream stopped reading: the connection was closed from Mew's side.
        case byStream
        /// The test ended it, as the core or the network would.
        case byEndpoint
    }

    struct Connection: Sendable {
        fileprivate let continuation: AsyncThrowingStream<Int, any Error>.Continuation
        fileprivate let ended: AsyncStream<Ending>

        func send(_ message: Int) { continuation.yield(message) }
        func fail(_ error: MihomoError) { continuation.finish(throwing: error) }
        func finish() { continuation.finish() }
        func ending() async -> Ending? { await ended.first { _ in true } }
    }

    let connections: AsyncStream<Connection>
    private let opening: AsyncStream<Connection>.Continuation
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init() {
        (connections, opening) = AsyncStream.makeStream(of: Connection.self, bufferingPolicy: .unbounded)
    }

    /// How many connections the stream has opened.
    var opened: Int { count.withLock { $0 } }

    func connect() -> AsyncThrowingStream<Int, any Error> {
        let (messages, continuation) = AsyncThrowingStream.makeStream(of: Int.self)
        let (ended, ending) = AsyncStream.makeStream(of: Ending.self, bufferingPolicy: .unbounded)
        continuation.onTermination = { termination in
            if case .cancelled = termination {
                ending.yield(.byStream)
            } else {
                ending.yield(.byEndpoint)
            }
            ending.finish()
        }
        count.withLock { $0 += 1 }
        opening.yield(Connection(continuation: continuation, ended: ended))
        return messages
    }
}
