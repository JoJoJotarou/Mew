import Foundation
import Mihomo
import MihomoLive
import Testing

/// The app's client against the pinned core, so a wrong path, method, body or error mapping
/// fails here. Like `MihomoContractTests`, it starts the core only under `make test-core`, and
/// everything it reaches is on 127.0.0.1.
@Suite(
    .enabled(
        if: ContractEnvironment.current != nil,
        "starts the pinned mihomo core, so it runs only under make test-core, which sets MEW_CORE"),
    .timeLimit(.minutes(1))
)
struct LiveMihomoClientTests {
    /// A `/`, a space, a `%` and non-ASCII letters, all of which must survive the URL path.
    static let awkwardName = "香港 01/IPLC 100%"

    @Test func readsAndWritesThroughTheController() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        #expect(try await client.version().version == environment.version)

        try await client.select(Self.awkwardName, in: "Select")
        let select = try JSONDecoder().decode(
            ProxyNode.self, from: await core.controller.request("GET", ["proxies", "Select"]).body)
        #expect(select.now == Self.awkwardName)
    }

    @Test func readsEveryListedEndpoint() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        let configs = try await client.configs()
        #expect(configs.mode == "rule")
        #expect(configs.mixedPort == Int(core.mixedPort))

        let proxies = try await client.proxies()
        #expect(proxies.proxies[Self.awkwardName] != nil)
        #expect(proxies.proxies["Select"]?.isGroup == true)

        let node = try await client.proxy(named: Self.awkwardName)
        #expect(node.name == Self.awkwardName)
        #expect(node.type == "Socks5")

        let rules = try await client.rules()
        #expect(rules.rules.count == 2)
        #expect(rules.rules.last?.type == "Match")

        let snapshot = try await client.connections()
        #expect(snapshot.connections.isEmpty)

        let proxyProviders = try await client.proxyProviders()
        #expect(proxyProviders.providers["inline-provider"]?.proxies.map(\.name) == ["provider-node"])

        let ruleProviders = try await client.ruleProviders()
        #expect(ruleProviders.providers["inline-rules"]?.ruleCount == 1)
    }

    @Test func closesEveryConnection() async throws {
        let environment = try #require(ContractEnvironment.current)
        let server = try await LocalHTTPServer()
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        let held = try await ProxiedConnection(
            session: core.controller.session, mixedPort: core.mixedPort, to: server.port)
        defer { held.close() }
        #expect(try await client.connections().connections.count == 1)

        try await client.closeAllConnections()
        #expect(try await client.connections().connections.isEmpty)
    }

    @Test func measuresDelays() async throws {
        let environment = try #require(ContractEnvironment.current)
        let server = try await LocalHTTPServer()
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        let testURL = "http://127.0.0.1:\(server.port)/generate_204"
        let direct = try await client.delay(of: "DIRECT", url: testURL, timeout: .seconds(1))
        #expect(direct.delay > 0)

        let group = try await client.groupDelay(of: "Select", url: testURL, timeout: .seconds(1))
        #expect(group["DIRECT"] != nil)

        let refused = await #expect(throws: MihomoError.self) {
            try await client.delay(of: Self.awkwardName, url: testURL, timeout: .seconds(1))
        }
        guard case .rejected(503, .some) = refused else {
            Issue.record("a node that cannot connect answered \(String(describing: refused))")
            return
        }
    }

    @Test func replacesTheWholeConfiguration() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        #expect(try await client.configs().mode == "rule")
        try await client.loadConfiguration(
            Self.configuration(controller: core.controller.port, mixed: core.mixedPort, mode: "global"))
        #expect(try await client.configs().mode == "global")
    }

    @Test func reportsWhatTheCoreRefused() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        defer { core.stop() }

        let stranger = LiveMihomoClient(port: core.controller.port, secret: "wrong-secret")
        await #expect(throws: MihomoError.unauthorized) { try await stranger.version() }
        await #expect(throws: MihomoError.rejected(status: 404, message: "Resource not found")) {
            try await client.select("DIRECT", in: "NoSuchGroup")
        }
        let refusal = await #expect(throws: MihomoError.self) { try await client.select("DIRECT", in: "Balance") }
        guard case .rejected(400, .some) = refusal else {
            Issue.record("a group that takes no pick answered \(String(describing: refusal))")
            return
        }
    }

    @Test func reportsACoreThatIsGoneOrSilent() async throws {
        let environment = try #require(ContractEnvironment.current)
        let (core, client) = try await Self.start(environment)
        core.stop()
        let gone = await #expect(throws: MihomoError.self) { try await client.version() }
        guard case .unreachable = gone else {
            Issue.record("a stopped core answered \(String(describing: gone))")
            return
        }

        // A port that is bound but not listening drops the connection attempt on macOS.
        let silent = try BoundPort()
        let waiting = LiveMihomoClient(port: silent.port, secret: "", timeout: .milliseconds(300))
        await #expect(throws: MihomoError.timedOut) { try await waiting.version() }
    }

    private static func start(_ environment: ContractEnvironment) async throws -> (CoreProcess, LiveMihomoClient) {
        try CoreProcess.reapOrphans()
        let (controllerPort, mixedPort) = (try BoundPort(), try BoundPort())
        let core = try await CoreProcess(
            executable: environment.core, version: environment.version, controllerPort: controllerPort,
            mixedPort: mixedPort,
            configuration: configuration(controller: controllerPort.port, mixed: mixedPort.port))
        return (core, LiveMihomoClient(port: core.controller.port, secret: core.controller.secret))
    }

    /// One node that never connects (nothing listens on port 9), a select group with an inline
    /// proxy provider, an inline rule provider and a group that takes no pick.
    private static func configuration(controller: UInt16, mixed: UInt16, mode: String = "rule") -> String {
        """
        mixed-port: \(mixed)
        bind-address: 127.0.0.1
        allow-lan: false
        ipv6: false
        mode: \(mode)
        log-level: info
        external-controller: 127.0.0.1:\(controller)
        geo-auto-update: false
        find-process-mode: off
        profile: {store-selected: false, store-fake-ip: false}
        dns: {enable: false}
        proxies:
          - {name: "\(awkwardName)", type: socks5, server: 127.0.0.1, port: 9}
        proxy-providers:
          inline-provider:
            type: inline
            payload:
              - {name: provider-node, type: socks5, server: 127.0.0.1, port: 9}
        proxy-groups:
          - {name: Select, type: select, proxies: [DIRECT, "\(awkwardName)"], use: [inline-provider]}
          - {name: Balance, type: load-balance, proxies: [DIRECT, "\(awkwardName)"], url: "http://127.0.0.1:9/", interval: 86400}
        rule-providers:
          inline-rules:
            type: inline
            behavior: domain
            payload:
              - example.com
        rules:
          - RULE-SET,inline-rules,DIRECT
          - MATCH,Select

        """
    }
}
