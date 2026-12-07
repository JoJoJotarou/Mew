import Foundation
import Mihomo
import MihomoLive
import Testing

/// The app's streams against the pinned core: messages decode, a stopped iteration closes its
/// connection, a core that goes away and comes back is reported and rejoined, and a wrong
/// secret ends the stream. Like `LiveMihomoClientTests`, it starts the core only under
/// `make test-core`, and everything it reaches is on 127.0.0.1.
@Suite(
    .enabled(
        if: ContractEnvironment.current != nil,
        "starts the pinned mihomo core, so it runs only under make test-core, which sets MEW_CORE"),
    .timeLimit(.minutes(1))
)
struct LiveMihomoStreamsTests {
    @Test func everyStreamDeliversMessages() async throws {
        let environment = try #require(ContractEnvironment.current)
        let server = try await LocalHTTPServer()
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        async let traffic = Self.messages(client.traffic(), count: 2)
        async let memory = Self.messages(client.memory(), count: 2)
        async let connections = Self.messages(client.connections(interval: .milliseconds(100)), count: 2)
        let mixedPort = core.mixedPort
        async let logs = Self.logMessages(client, mixedPort: mixedPort, server: server.port)

        #expect(try await traffic.count == 2)
        #expect(try await memory.count == 2)
        #expect(try await connections.count == 2)
        let lines = try await logs
        #expect(lines.allSatisfy { $0.level == .info && $0.payload.contains("127.0.0.1:\(server.port)") })
    }

    /// The relay sits between the client and the controller, so it sees the socket close.
    @Test func stoppingTheIterationClosesTheConnection() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, _) = try await Self.start(environment)
        defer { core.stop() }
        let relay = try await TCPRelay(to: core.controller.port)
        let client = LiveMihomoClient(port: relay.port, secret: core.controller.secret)

        // Leaving the loop.
        for try await event in client.traffic() {
            guard case .message = event else {
                Issue.record("the stream reported \(event) before a message")
                return
            }
            break
        }
        #expect(await relay.next(.closed))

        // Cancelling the task that iterates.
        let (received, receiving) = AsyncStream.makeStream(of: Void.self)
        let consumer = Task {
            for try await case .message in client.memory() { receiving.yield() }
        }
        #expect(await received.first { true } != nil)
        consumer.cancel()
        #expect(await relay.next(.closed))
        try await consumer.value
    }

    @Test func reportsTheCoreGoneAndRejoinsItOnTheSamePort() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, _) = try await Self.start(environment)
        defer { core.stop() }
        // An attempt that lands while the restarted core's port is bound but not yet
        // listening waits out the timeout, so it stays short.
        let client = LiveMihomoClient(port: core.controller.port, secret: core.controller.secret, timeout: .seconds(1))

        let (events, forwarding) = AsyncStream.makeStream(of: MihomoStreamEvent<TrafficSample>.self)
        let consumer = Task {
            defer { forwarding.finish() }
            for try await event in client.traffic() { forwarding.yield(event) }
        }
        defer { consumer.cancel() }

        #expect(await events.first { $0.isMessage } != nil)
        core.stop()
        let gone = await events.first { !$0.isMessage }
        guard case .disconnected(.unreachable)? = gone else {
            Issue.record("a stopped core was reported as \(String(describing: gone))")
            return
        }

        let back = try await Self.startCore(
            environment, controllerPort: BoundPort(reusing: core.controller.port), secret: core.controller.secret)
        defer { back.stop() }
        #expect(await events.first { $0.isMessage } != nil)
        #expect(await events.first { $0.isMessage } != nil, "the stream keeps going after it rejoined")
    }

    @Test func aWrongSecretEndsTheStream() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, _) = try await Self.start(environment)
        defer { core.stop() }
        let stranger = LiveMihomoClient(port: core.controller.port, secret: "wrong-secret")

        do {
            for try await event in stranger.traffic() {
                Issue.record("a wrong secret got \(event)")
            }
            Issue.record("the stream ended without an error")
        } catch {
            #expect(error as? MihomoError == .unauthorized)
        }
    }

    @Test func aLevelTheCoreDoesNotKnowEndsTheStream() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        do {
            for try await event in client.logs(level: .other("verbose")) {
                Issue.record("an unknown level got \(event)")
            }
            Issue.record("the stream ended without an error")
        } catch {
            guard case .rejected(400, _)? = error as? MihomoError else {
                Issue.record("an unknown level ended with \(error)")
                return
            }
        }
    }

    /// The client's timeout bounds opening a connection, not the wait for the next message:
    /// a log that stays quiet longer than the timeout is not a dropped connection.
    @Test func aQuietStreamOutlivesTheTimeout() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, _) = try await Self.start(environment)
        defer { core.stop() }
        let client = LiveMihomoClient(port: core.controller.port, secret: core.controller.secret, timeout: .seconds(1))

        let quiet = Task {
            var events: [MihomoStreamEvent<LogMessage>] = []
            for try await event in client.logs(level: .error) { events.append(event) }
            return events
        }
        // Traffic sends a sample a second, so three take at least two seconds.
        _ = try await Self.messages(client.traffic(), count: 3)
        quiet.cancel()
        #expect(try await quiet.value.isEmpty)
    }

    /// The first `count` messages, closing the stream after them; a disconnection fails.
    private static func messages<Message>(_ stream: MihomoStream<Message>, count: Int) async throws -> [Message] {
        var messages: [Message] = []
        for try await event in stream {
            switch event {
            case .message(let message):
                messages.append(message)
                if messages.count == count { return messages }
            case .disconnected(let reason):
                throw ContractError.unexpectedResponse("the stream dropped: \(reason)")
            }
        }
        throw ContractError.unexpectedResponse("the stream ended after \(messages.count) messages")
    }

    /// The core logs only what happens after a client subscribes, so connections go through
    /// it until two log messages have arrived.
    private static func logMessages(_ client: LiveMihomoClient, mixedPort: UInt16, server: UInt16) async throws
        -> [LogMessage]
    {
        try await withThrowingTaskGroup(of: [LogMessage]?.self) { group in
            group.addTask { try await messages(client.logs(level: .info), count: 2) }
            group.addTask {
                while !Task.isCancelled {
                    try await ProxiedConnection(mixedPort: mixedPort, to: server).close()
                }
                return nil
            }
            while let result = try await group.next() {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            throw ContractError.unexpectedResponse("/logs closed before sending two messages")
        }
    }

    private static func start(_ environment: ContractEnvironment) async throws -> (CoreProcess, LiveMihomoClient) {
        let core = try await startCore(environment, controllerPort: BoundPort())
        return (core, LiveMihomoClient(port: core.controller.port, secret: core.controller.secret))
    }

    /// `LiveMihomoClientTests.start`'s way, with the controller port and the secret given, so
    /// a core can come back where a stopped one was.
    private static func startCore(
        _ environment: ContractEnvironment, controllerPort: BoundPort, secret: String = UUID().uuidString
    ) async throws -> CoreProcess {
        try CoreProcess.reapOrphans()
        let mixedPort = try BoundPort()
        return try await CoreProcess(
            executable: environment.core, version: environment.version, controllerPort: controllerPort,
            mixedPort: mixedPort,
            configuration: configuration(controller: controllerPort.port, mixed: mixedPort.port), secret: secret)
    }

    /// Everything goes DIRECT, and every connection is logged at info.
    private static func configuration(controller: UInt16, mixed: UInt16) -> String {
        """
        mixed-port: \(mixed)
        bind-address: 127.0.0.1
        allow-lan: false
        ipv6: false
        mode: rule
        log-level: info
        external-controller: 127.0.0.1:\(controller)
        geo-auto-update: false
        find-process-mode: off
        profile: {store-selected: false, store-fake-ip: false}
        dns: {enable: false}
        rules:
          - MATCH,DIRECT

        """
    }
}

extension MihomoStreamEvent {
    fileprivate var isMessage: Bool {
        if case .message = self { true } else { false }
    }
}
