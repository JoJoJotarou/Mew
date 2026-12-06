import Foundation
import Testing

/// The controller API has no version of its own; Mew pins the core and checks its real
/// responses here. The test starts the pinned core with every proxy server and test URL on
/// 127.0.0.1 (nodes point at a local port that hangs up), records every endpoint Mew decodes, and
/// compares their structure with `Fixtures/<version>/` (`MEW_RECORD=1` rewrites them).
@Suite(
    .enabled(
        if: ContractEnvironment.current != nil,
        "starts the pinned mihomo core, so it runs only under make test-core, which sets MEW_CORE"),
    .timeLimit(.minutes(1))
)
struct MihomoContractTests {
    @Test func controllerAnswersAsRecorded() async throws {
        let environment = try #require(ContractEnvironment.current)
        try #require(!environment.version.isEmpty, "MEW_CORE_VERSION must name the pinned core; run make test-core")
        try CoreProcess.reapOrphans()
        let server = try await LocalHTTPServer()
        let hangUpServer = try await LocalHTTPServer(hangingUp: true)
        let hangUpPort = hangUpServer.port
        let (controllerPort, mixedPort) = (try BoundPort(), try BoundPort())
        let core = try await CoreProcess(
            executable: environment.core, version: environment.version, controllerPort: controllerPort,
            mixedPort: mixedPort,
            configuration: Self.configuration(
                controller: controllerPort.port, mixed: mixedPort.port, server: server.port, hangUp: hangUpPort))
        defer { core.stop() }

        let recorded = try await Self.record(core: core, server: server.port, hangUp: hangUpPort)
        let directory = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/\(environment.version)")
        if environment.record {
            try Self.write(recorded, to: directory)
        } else {
            try Self.compare(recorded, with: directory)
        }
    }

    /// Nodes of several protocols, all at a local port that hangs up so none connects; every
    /// group type, an inline proxy provider and an inline rule provider. Local traffic goes
    /// DIRECT, the rest to Select.
    private static func configuration(controller: UInt16, mixed: UInt16, server: UInt16, hangUp: UInt16) -> String {
        let testURL = "http://127.0.0.1:\(server)/generate_204"
        return """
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
            proxies:
              - {name: ss-node, type: ss, server: 127.0.0.1, port: \(hangUp), cipher: aes-128-gcm, password: fixture}
              - {name: vmess-node, type: vmess, server: 127.0.0.1, port: \(hangUp), uuid: 2d2c2f43-3c9e-4f37-9bb4-0b6a1d8c1f00, alterId: 0, cipher: auto}
              - {name: trojan-node, type: trojan, server: 127.0.0.1, port: \(hangUp), password: fixture, sni: example.invalid}
              - {name: hysteria2-node, type: hysteria2, server: 127.0.0.1, port: \(hangUp), password: fixture}
            proxy-providers:
              inline-provider:
                type: inline
                payload:
                  - {name: socks-node, type: socks5, server: 127.0.0.1, port: \(hangUp)}
            proxy-groups:
              - {name: Select, type: select, proxies: [ss-node, vmess-node, trojan-node, hysteria2-node, Auto, Fallback, Balance, DIRECT], use: [inline-provider]}
              - {name: Auto, type: url-test, proxies: [ss-node, vmess-node, DIRECT], url: "\(testURL)", interval: 86400}
              - {name: Fallback, type: fallback, proxies: [trojan-node, DIRECT], url: "\(testURL)", interval: 86400}
              - {name: Balance, type: load-balance, proxies: [ss-node, vmess-node], url: "\(testURL)", interval: 86400, strategy: consistent-hashing}
            rule-providers:
              inline-rules:
                type: inline
                behavior: domain
                payload:
                  - example.com
                  - example.net
                  - example.org
            rules:
              - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
              - RULE-SET,inline-rules,DIRECT
              - MATCH,Select

            """
    }

    /// Fixture file name -> contents, for every endpoint Mew reads or writes.
    private static func record(core: CoreProcess, server: UInt16, hangUp: UInt16) async throws -> [String: Data] {
        let api = core.controller
        let mixedPort = core.mixedPort
        var fixtures: [String: Data] = [:]
        func rest(
            _ name: String, _ path: [String], method: String = "GET", query: [String: String] = [:],
            body: String? = nil, secret: String? = nil
        ) async throws {
            fixtures[name] = try Fixtures.rest(
                await api.request(method, path, query: query, body: body, secret: secret))
        }

        // Delay tests first, so the proxy listings below carry history.
        let reachable = ["url": "http://127.0.0.1:\(server)/generate_204", "timeout": "1000"]
        let unreachable = ["url": "http://127.0.0.1:\(hangUp)/unreachable", "timeout": "1000"]
        try await rest("GET-proxies-DIRECT-delay.json", ["proxies", "DIRECT", "delay"], query: reachable)
        try await rest("GET-proxies-DIRECT-delay.unreachable.json", ["proxies", "DIRECT", "delay"], query: unreachable)
        // A url-test group answers a group test with its last successful check for a while,
        // whatever the URL (its startup check counts), so these test the select group.
        try await rest("GET-group-Select-delay.json", ["group", "Select", "delay"], query: reachable)
        try await rest("GET-group-Select-delay.unreachable.json", ["group", "Select", "delay"], query: unreachable)

        // A connection held open through the core fills /connections.
        let held = try await ProxiedConnection(session: api.session, mixedPort: mixedPort, to: server)
        defer { held.close() }

        try await rest("GET-version.json", ["version"])
        try await rest("GET-configs.json", ["configs"])
        try await rest("GET-proxies.json", ["proxies"])
        try await rest("GET-proxies-Select.json", ["proxies", "Select"])
        try await rest("GET-proxies-ss-node.json", ["proxies", "ss-node"])
        try await rest("GET-rules.json", ["rules"])
        try await rest("GET-connections.json", ["connections"])
        try await rest("GET-providers-proxies.json", ["providers", "proxies"])
        try await rest("GET-providers-rules.json", ["providers", "rules"])

        async let traffic = api.messages(["traffic"], count: 3)
        async let memory = api.messages(["memory"], count: 3)
        async let connections = api.messages(["connections"], count: 3)
        async let logs = logMessages(api: api, mixedPort: mixedPort, server: server)
        fixtures["WS-traffic.json"] = try Fixtures.messages(await traffic)
        fixtures["WS-memory.json"] = try Fixtures.messages(await memory)
        fixtures["WS-connections.json"] = try Fixtures.messages(await connections)
        fixtures["WS-logs.json"] = try Fixtures.messages(await logs)

        try await rest("PATCH-configs.json", ["configs"], method: "PATCH", body: #"{"mode":"global"}"#)
        try await rest("PUT-proxies-Select.json", ["proxies", "Select"], method: "PUT", body: #"{"name":"DIRECT"}"#)
        try await rest("GET-version.unauthorized.json", ["version"], secret: "wrong-secret")
        try await rest("GET-proxies-NoSuchProxy.json", ["proxies", "NoSuchProxy"])
        return fixtures
    }

    /// The core logs only what happens after a client subscribes, so connections go
    /// through it until three log messages have arrived.
    private static func logMessages(api: ControllerClient, mixedPort: UInt16, server: UInt16) async throws -> [Data] {
        return try await withThrowingTaskGroup(of: [Data]?.self) { group in
            group.addTask { try await api.messages(["logs"], query: ["level": "info"], count: 3) }
            group.addTask {
                while !Task.isCancelled {
                    try await ProxiedConnection(session: api.session, mixedPort: mixedPort, to: server).close()
                }
                return nil
            }
            while let result = try await group.next() {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            throw ContractError.unexpectedResponse("/logs closed before sending three messages")
        }
    }

    private static func write(_ fixtures: [String: Data], to directory: URL) throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, data) in fixtures {
            try data.write(to: directory.appending(path: name))
        }
    }

    private static func compare(_ fixtures: [String: Data], with directory: URL) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            Issue.record("no fixtures at \(directory.path); record them with make test-core RECORD=1")
            return
        }
        let committed = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        for name in committed.subtracting(fixtures.keys).sorted() {
            Issue.record("\(name) is no longer recorded; rerun make test-core RECORD=1 to drop it")
        }
        for (name, live) in fixtures.sorted(by: { $0.key < $1.key }) {
            guard committed.contains(name) else {
                Issue.record("\(name) has no fixture; record it with make test-core RECORD=1")
                continue
            }
            let differences = try Fixtures.differences(
                fixture: Data(contentsOf: directory.appending(path: name)), live: live)
            if !differences.isEmpty {
                Issue.record(
                    Comment(
                        rawValue: "\(name) changed shape:\n"
                            + differences.map { "  \($0)" }.joined(separator: "\n")))
            }
        }
    }
}
