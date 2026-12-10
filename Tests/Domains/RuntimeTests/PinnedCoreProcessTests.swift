import Darwin
import Foundation
import Mihomo
import MihomoLive
import Network
import Profiles
import Runtime
import Testing
import os

@testable import RuntimeLive

/// `LiveCoreProcess` with the pinned core and GEO data that `make test-core` names in
/// MEW_CORE, MEW_CORE_VERSION and MEW_GEO. Everything the configuration reaches is on
/// 127.0.0.1.
@Suite(
    .enabled(
        if: PinnedCore.current != nil,
        "starts the pinned mihomo core, so it runs only under make test-core, which sets MEW_CORE and MEW_GEO"),
    .timeLimit(.minutes(1))
)
final class PinnedCoreProcessTests {
    private let scratch: Scratch
    private let home: URL

    init() throws {
        scratch = try Scratch()
        home = scratch.url.appending(path: "home")
    }

    @Test func startsReadyAndStopsTheCore() async throws {
        let pinned = try #require(PinnedCore.current)
        let process = Self.process(pinned, home: home)
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())

        let client = try await process.start(configuration: Self.configuration(ports), ports: ports)

        #expect(try await client.version().version == pinned.version)
        let core = try #require(try Self.pid(in: home, "core.pid"))
        let supervisor = try #require(try Self.pid(in: home, "core-supervisor.pid"))
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "geoip.metadb").path))

        await process.stop()

        // Complete once stop returns: it waits for the last line.
        let log = try String(contentsOf: home.appending(path: "logs/core.log"), encoding: .utf8)
        #expect(log.contains("Mixed(http+socks) proxy listening at"))
        #expect(!Support.isAlive(core))
        #expect(!Support.isAlive(supervisor))
        #expect(try Self.pid(in: home, "core.pid") == nil)
    }

    /// The core listens, and completes SOCKS5 greetings, before it has loaded its providers,
    /// but closes every connection until then. A rule provider whose server never answers
    /// holds it there for the provider's 20 s download timeout.
    @Test func isNotReadyWhileItLoadsProviders() async throws {
        let pinned = try #require(PinnedCore.current)
        let silent = try Listener()
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let configuration =
            Self.configuration(ports, rules: ["RULE-SET,silent,DIRECT", "MATCH,DIRECT"])
                + """

                rule-providers:
                  silent:
                    type: http
                    behavior: domain
                    url: http://127.0.0.1:\(silent.port)/rules.yaml
                    path: ./silent.yaml
                    interval: 86400
                """
        // Half the provider's 20 s: the start times out inside the window, and the controller
        // and the SOCKS5 handshake (which the reason shows passed) have 10 s even when the
        // first run of a fresh build waits on the system's check of each new executable.
        let process = Self.process(pinned, home: home, readyTimeout: .seconds(10))
        // Left by an earlier run: it must not make this start look ready.
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data().write(to: home.appending(path: "core.forwarding"))

        let error = await #expect(throws: CoreProcessError.self) {
            try await process.start(configuration: configuration, ports: ports)
        }

        // The checks run in order, so this reason means the version, /configs and the SOCKS5
        // handshake all passed while the core was not forwarding yet.
        guard case .notReady(let reason, let log) = error else {
            Issue.record("expected notReady, got \(String(describing: error))")
            return
        }
        #expect(reason.contains("has not run its post-up command"))
        #expect(log.contains { $0.contains("Start initial provider silent") })
        await process.stop()
    }

    @Test func endsTheCoreASupervisorKilledWithSIGKILLLeft() async throws {
        let pinned = try #require(PinnedCore.current)
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let first = Self.process(pinned, home: home)
        _ = try await first.start(configuration: Self.configuration(ports), ports: ports)
        let orphan = try #require(try Self.pid(in: home, "core.pid"))
        let supervisor = try #require(try Self.pid(in: home, "core-supervisor.pid"))

        kill(supervisor, SIGKILL)
        #expect(Support.exits(supervisor, within: 2))
        #expect(Support.isAlive(orphan))

        // The orphan still holds both ports: the start must end it to pass its port check.
        let second = Self.process(pinned, home: home)
        let client: any MihomoClient
        do {
            client = try await second.start(configuration: Self.configuration(ports), ports: ports)
        } catch {
            Issue.record(
                error, "orphan \(orphan) alive: \(Support.isAlive(orphan)), parent: \(Support.parent(of: orphan))")
            kill(orphan, SIGKILL)
            return
        }
        #expect(!Support.isAlive(orphan))
        #expect(try await client.version().version == pinned.version)
        await second.stop()
    }

    /// The core can start and become ready within one round of checks (here the stand-in
    /// supervisor starts it only once the first round asks for the version); the start must
    /// still record it, or a later start could not end it once its supervisor is gone.
    @Test func recordsACoreThatBecomesReadyWithinOneRoundOfChecks() async throws {
        let pinned = try #require(PinnedCore.current)
        let go = scratch.url.appending(path: "go")
        guard mkfifo(go.path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let marker = home.appending(path: "core.forwarding")
        // Nothing before the core may start a child: the start would take it for the core.
        let supervisor = try scratch.script(
            "supervisor",
            """
            [ "$1" = --warm-up ] && exit 0
            read _ < '\(go.path)'
            exec 3<&0
            "$@" <&3 3<&- &
            core=$!
            trap 'kill $core; wait $core; exit 143' TERM
            wait $core
            """)
        try Support.warmUp([supervisor])
        let ports = try CorePorts(mixed: Support.freePort(), controller: Support.freePort())
        let process = LiveCoreProcess(
            core: pinned.core, supervisor: supervisor, geoData: pinned.geo, version: pinned.version, home: home,
            readyTimeout: .seconds(10),
            makeClient: { port, secret in
                GatedClient(LiveMihomoClient(port: port, secret: secret), go: go, marker: marker)
            },
            controllerPortReadyCheck: { _ in true }
        )

        _ = try await process.start(configuration: Self.configuration(ports), ports: ports)
        let core = try Self.pid(in: home, "core.pid")
        let supervisorPID = try Self.pid(in: home, "core-supervisor.pid")
        await process.stop()

        let recorded = try #require(core, "the start returned without recording the core")
        #expect(supervisorPID != nil)
        #expect(!Support.isAlive(recorded))
    }

    @Test func coreControllerAppliesStandbyProxiesAndReloadsSubscription() async throws {
        let pinned = try #require(PinnedCore.current)
        let bundle = RuntimeBundle(
            core: pinned.core,
            supervisor: Support.supervisor,
            geoData: pinned.geo,
            version: pinned.version,
            home: home
        )
        let process = bundle.makeProcess { port, secret in LiveMihomoClient(port: port, secret: secret) }
        let controller = await CoreController(process: process)
        let targetServer = try await LoopbackHTTPTarget()

        let standbyControllerPort = try Support.freePort()
        let standbySettings = CoreSettings(
            mixedPort: try Support.freePort(),
            controllerPort: standbyControllerPort,
            mode: .rule
        )
        await controller.apply(profile: .standby, settings: standbySettings)

        let standbyState = await controller.state
        guard case .running(let standbyInfo) = standbyState else {
            Issue.record("expected .running after standby apply, got \(standbyState)")
            await controller.stop()
            return
        }
        #expect(standbyInfo.profile == .standby)
        #expect(
            standbyInfo.ports == CorePorts(mixed: standbySettings.mixedPort, controller: standbyControllerPort)
        )
        #expect(standbyInfo.mode == .rule)
        let standbyClient = try #require(await controller.client)
        let standbyConfigs = try await standbyClient.configs()
        #expect(standbyConfigs.mixedPort == Int(standbySettings.mixedPort))
        #expect(standbyConfigs.mode.lowercased() == "rule")
        let firstCorePID = try #require(try Self.pid(in: home, "core.pid"))
        try await HTTPConnectProbe.verify(mixedPort: standbySettings.mixedPort, targetPort: targetServer.port)

        let subscriptionYAML = Data(
            """
            mixed-port: 1080
            mode: rule
            rules:
              - MATCH,DIRECT
            """.utf8)
        let subSettings = CoreSettings(
            mixedPort: try Support.freePort(),
            controllerPort: try Support.freePort(),
            mode: .direct
        )
        await controller.apply(
            profile: .subscription(id: "real-sub", name: "Real Sub", rawYAML: subscriptionYAML),
            settings: subSettings
        )

        #expect(!Support.isAlive(firstCorePID))
        let subState = await controller.state
        guard case .running(let subInfo) = subState else {
            Issue.record("expected .running after subscription reload, got \(subState)")
            await controller.stop()
            return
        }
        #expect(subInfo.profile == .subscription(id: "real-sub", name: "Real Sub"))
        #expect(subInfo.mode == .direct)
        let subClient = try #require(await controller.client)
        let subConfigs = try await subClient.configs()
        #expect(subConfigs.mixedPort == Int(subSettings.mixedPort))
        #expect(subConfigs.mode.lowercased() == "direct")
        try await HTTPConnectProbe.verify(mixedPort: subSettings.mixedPort, targetPort: targetServer.port)

        await controller.stop()
        #expect(await controller.state == .stopped)
        #expect(await controller.client == nil)
        #expect(try Self.pid(in: home, "core.pid") == nil)

        let log = try String(contentsOf: bundle.logsDirectory.appending(path: "core.log"), encoding: .utf8)
        let geoErrorLines = log.split(whereSeparator: \.isNewline).filter { line in
            let lower = line.lowercased()
            return lower.contains("geo") && (lower.contains("level=error") || lower.contains("err="))
        }
        #expect(geoErrorLines.isEmpty, "unexpected GEO auto-update errors in core.log: \(geoErrorLines)")
    }

    @Test func coreControllerAutoAllocatesEphemeralControllerPortWithPinnedCore() async throws {
        let pinned = try #require(PinnedCore.current)
        let bundle = RuntimeBundle(
            core: pinned.core,
            supervisor: Support.supervisor,
            geoData: pinned.geo,
            version: pinned.version,
            home: home
        )
        let process = bundle.makeProcess { port, secret in LiveMihomoClient(port: port, secret: secret) }
        let controller = await CoreController(process: process)
        let targetServer = try await LoopbackHTTPTarget()

        let mixedPort = try Support.freePort()
        await controller.apply(
            profile: .standby,
            settings: CoreSettings(mixedPort: mixedPort, controllerPort: nil, mode: .rule)
        )

        let runningState = await controller.state
        guard case .running(let info) = runningState else {
            Issue.record("expected .running with auto controller port, got \(runningState)")
            await controller.stop()
            return
        }
        #expect(info.ports.mixed == mixedPort)
        #expect(info.ports.controller > 0)
        #expect(info.ports.controller != mixedPort)
        try await HTTPConnectProbe.verify(mixedPort: mixedPort, targetPort: targetServer.port)

        let client = try #require(await controller.client)
        #expect(try await client.version().version == pinned.version)

        await controller.stop()
        #expect(await controller.state == .stopped)
    }

    private static func process(_ pinned: PinnedCore, home: URL, readyTimeout: Duration = .seconds(10))
        -> LiveCoreProcess
    {
        LiveCoreProcess(
            core: pinned.core, supervisor: Support.supervisor, geoData: pinned.geo, version: pinned.version, home: home,
            readyTimeout: readyTimeout
        ) { port, secret in LiveMihomoClient(port: port, secret: secret) }
    }

    /// The PID in the home's file `name`; nil once the file is gone.
    private static func pid(in home: URL, _ name: String) throws -> pid_t? {
        let file = home.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let text = try String(contentsOf: file, encoding: .utf8)
        // A record is the PID, then the executable's path.
        guard let line = text.split(separator: "\n").first, let pid = pid_t(line) else {
            Issue.record("\(name) holds \(text), not a PID")
            return nil
        }
        return pid
    }

    private static func configuration(_ ports: CorePorts, rules: [String] = ["MATCH,DIRECT"]) -> String {
        """
        mixed-port: \(ports.mixed)
        bind-address: 127.0.0.1
        allow-lan: false
        ipv6: false
        mode: rule
        log-level: info
        external-controller: 127.0.0.1:\(ports.controller)
        geo-auto-update: false
        find-process-mode: off
        profile: {store-selected: false, store-fake-ip: false}
        dns: {enable: false}
        rules:
        \(rules.map { "  - \($0)" }.joined(separator: "\n"))
        """
    }
}

struct PinnedCore {
    let core: URL
    let version: String
    let geo: URL

    static let current: PinnedCore? = {
        let environment = ProcessInfo.processInfo.environment
        guard let core = environment["MEW_CORE"], !core.isEmpty, let geo = environment["MEW_GEO"], !geo.isEmpty else {
            return nil
        }
        return PinnedCore(
            core: URL(filePath: core), version: environment["MEW_CORE_VERSION"] ?? "", geo: URL(filePath: geo))
    }()
}

private final class LoopbackHTTPTarget: Sendable {
    let port: UInt16
    private let listener: NWListener

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "LoopbackHTTPTarget")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.serve(connection, pending: Data())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(initialState: continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: pending.withLock { $0.take() }?.resume()
                case .failed(let error): pending.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled: pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw POSIXError(.EADDRNOTAVAIL)
        }
        self.listener = listener
        self.port = port
    }

    deinit { listener.cancel() }

    private static func serve(_ connection: NWConnection, pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
            var buffer = pending + (data ?? Data())
            let headerEnd = Data("\r\n\r\n".utf8)
            while let range = buffer.range(of: headerEnd) {
                buffer.removeSubrange(..<range.upperBound)
                connection.send(
                    content: Data("HTTP/1.1 204 No Content\r\n\r\n".utf8),
                    completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                serve(connection, pending: buffer)
            }
        }
    }
}

private enum HTTPConnectProbe {
    static func verify(mixedPort: UInt16, targetPort: UInt16) async throws {
        guard let port = NWEndpoint.Port(rawValue: mixedPort) else {
            throw POSIXError(.EINVAL)
        }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { connection.cancel() }
        try await start(connection)
        let target = "127.0.0.1:\(targetPort)"
        try await send("CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n\r\n", over: connection)
        let connectResponse = try await readHead(from: connection)
        #expect(connectResponse.hasPrefix("HTTP/1.1 200"))
        try await send("GET /ping HTTP/1.1\r\nHost: \(target)\r\n\r\n", over: connection)
        let targetResponse = try await readHead(from: connection)
        #expect(targetResponse.hasPrefix("HTTP/1.1 204"))
    }

    private static func start(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(initialState: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: pending.withLock { $0.take() }?.resume()
                case .failed(let error): pending.withLock { $0.take() }?.resume(throwing: error)
                case .cancelled: pending.withLock { $0.take() }?.resume(throwing: CancellationError())
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "HTTPConnectProbe"))
        }
    }

    private static func send(_ text: String, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: Data(text.utf8),
                completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
        }
    }

    private static func readHead(from connection: NWConnection) async throws -> String {
        var head = Data()
        let end = Data("\r\n\r\n".utf8)
        while head.range(of: end) == nil {
            let chunk = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Data?, any Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if isComplete && data == nil {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: data)
                    }
                }
            }
            guard let chunk else { break }
            head.append(chunk)
        }
        return String(decoding: head, as: UTF8.self)
    }
}
