import Foundation
import Profiles
import Testing
import Yams

private let settings = ComposerSettings(mixedPort: 7899, controllerPort: 9091, mode: .rule)

private func compose(_ yaml: String, id: String = "sub1") throws -> RuntimeConfig {
    try ProfileComposer.compose(subscription: Data(yaml.utf8), profileID: id, settings: settings)
}

private func document(_ config: RuntimeConfig) throws -> Node {
    try #require(try Yams.compose(yaml: String(decoding: config.yaml, as: UTF8.self)))
}

private func keys(_ node: Node?) -> [String] {
    node?.mapping.map { $0.keys.compactMap(\.string) } ?? []
}

private func value(at path: [String], in node: Node) -> Node? {
    path.reduce(Optional(node)) { node, key in node?[key] }
}

/// One composition rule: the subscription, the key it touches, the value the core gets
/// (nil: no such key) and the override Mew reports (nil: none).
struct ComposeCase: CustomTestStringConvertible, Sendable {
    let name: String
    let yaml: String
    let keyPath: [String]
    let expected: String?
    let override: Override?

    var testDescription: String { name }

    init(_ name: String, _ yaml: String, _ keyPath: [String], _ expected: String?, _ override: Override?) {
        self.name = name
        self.yaml = yaml
        self.keyPath = keyPath
        self.expected = expected
        self.override = override
    }
}

private func changed(_ keyPath: [String], _ original: String?, _ written: String, _ reason: OverrideReason)
    -> Override
{
    Override(keyPath: keyPath, original: original.map(OriginalValue.value) ?? .absent, written: written, reason: reason)
}

private func withheld(_ keyPath: [String], _ written: String, _ reason: OverrideReason) -> Override {
    Override(keyPath: keyPath, original: .withheld, written: written, reason: reason)
}

private let cases: [ComposeCase] = [
    ComposeCase(
        "port goes to 0", "port: 7890", ["port"], "0", changed(["port"], "7890", "0", .listenOnMewPort)),
    ComposeCase(
        "socks-port goes to 0", "socks-port: 7891", ["socks-port"], "0",
        changed(["socks-port"], "7891", "0", .listenOnMewPort)),
    ComposeCase(
        "redir-port is written when absent", "rules: []", ["redir-port"], "0",
        changed(["redir-port"], nil, "0", .listenOnMewPort)),
    ComposeCase(
        "tproxy-port goes to 0", "tproxy-port: 7893", ["tproxy-port"], "0",
        changed(["tproxy-port"], "7893", "0", .listenOnMewPort)),
    ComposeCase("a port already 0 is no override", "port: 0", ["port"], "0", nil),
    ComposeCase(
        "mixed-port comes from settings", "mixed-port: 7890", ["mixed-port"], "7899",
        changed(["mixed-port"], "7890", "7899", .listenOnMewPort)),
    ComposeCase("mixed-port equal to settings is no override", "mixed-port: 7899", ["mixed-port"], "7899", nil),
    ComposeCase(
        "external-controller binds loopback", "external-controller: 0.0.0.0:9090", ["external-controller"],
        "127.0.0.1:9091",
        changed(["external-controller"], "0.0.0.0:9090", "127.0.0.1:9091", .controllerOnLoopback)),
    ComposeCase(
        "external-controller-tls is cleared", "external-controller-tls: 0.0.0.0:9443",
        ["external-controller-tls"], "''",
        changed(["external-controller-tls"], "0.0.0.0:9443", "", .noOtherController)),
    ComposeCase(
        "external-controller-unix is cleared", "external-controller-unix: mihomo.sock",
        ["external-controller-unix"], "''",
        changed(["external-controller-unix"], "mihomo.sock", "", .noOtherController)),
    ComposeCase(
        "external-controller-pipe is cleared", "external-controller-pipe: \\\\.\\pipe\\mihomo",
        ["external-controller-pipe"], "''",
        changed(["external-controller-pipe"], "\\\\.\\pipe\\mihomo", "", .noOtherController)),
    ComposeCase(
        "external-ui is cleared", "external-ui: ui", ["external-ui"], "''",
        changed(["external-ui"], "ui", "", .noOtherController)),
    ComposeCase(
        "external-ui-url is cleared", "external-ui-url: https://example.com/ui.zip", ["external-ui-url"], "''",
        withheld(["external-ui-url"], "", .noOtherController)),
    ComposeCase("an empty external-ui is no override", "external-ui: \"\"", ["external-ui"], "''", nil),
    ComposeCase("secret is left to the environment", "secret: s3cret", ["secret"], "s3cret", nil),
    ComposeCase(
        "listeners are dropped", "listeners:\n  - {name: in, type: socks, port: 1080}", ["listeners"], "[]",
        withheld(["listeners"], "[]", .noExtraInbound)),
    ComposeCase(
        "tunnels are dropped", "tunnels:\n  - tcp/udp,127.0.0.1:6553,8.8.8.8:53,proxy", ["tunnels"], "[]",
        withheld(["tunnels"], "[]", .noExtraInbound)),
    ComposeCase(
        "no tunnels is shown as absent", "rules: []", ["tunnels"], "[]",
        changed(["tunnels"], nil, "[]", .noExtraInbound)),
    ComposeCase(
        "ss-config is cleared", "ss-config: ss://aes-128-gcm:x@:8388", ["ss-config"], "''",
        withheld(["ss-config"], "", .noExtraInbound)),
    ComposeCase(
        "vmess-config is cleared", "vmess-config: vmess://x@:10086", ["vmess-config"], "''",
        withheld(["vmess-config"], "", .noExtraInbound)),
    ComposeCase(
        "tuic-server is disabled", "tuic-server: {enable: true, listen: 0.0.0.0:10443}", ["tuic-server"],
        "{enable: false}",
        withheld(["tuic-server"], "{enable: false}", .noExtraInbound)),
    ComposeCase(
        "ntp cannot set the clock", "ntp: {enable: true, write-to-system: true, server: time.apple.com}",
        ["ntp", "write-to-system"], "false",
        changed(["ntp", "write-to-system"], "true", "false", .keepSystemClock)),
    ComposeCase(
        "ntp keeps its other keys", "ntp: {enable: true, write-to-system: true, server: time.apple.com}",
        ["ntp", "server"], "time.apple.com", nil),
    ComposeCase("no ntp adds no ntp", "rules: []", ["ntp"], nil, nil),
    ComposeCase(
        "allow-lan goes off", "allow-lan: true", ["allow-lan"], "false",
        changed(["allow-lan"], "true", "false", .loopbackOnly)),
    ComposeCase("allow-lan already off is no override", "allow-lan: false", ["allow-lan"], "false", nil),
    ComposeCase(
        "bind-address goes to loopback", "bind-address: '*'", ["bind-address"], "127.0.0.1",
        changed(["bind-address"], "*", "127.0.0.1", .loopbackOnly)),
    ComposeCase(
        "authentication is dropped", "authentication: [\"user:pass\"]", ["authentication"], "[]",
        withheld(["authentication"], "[]", .noSubscriptionAuthentication)),
    ComposeCase(
        "skip-auth-prefixes are dropped", "skip-auth-prefixes: [127.0.0.1/8]", ["skip-auth-prefixes"], "[]",
        changed(["skip-auth-prefixes"], "- 127.0.0.1/8", "[]", .noSubscriptionAuthentication)),
    ComposeCase(
        "mode comes from settings", "mode: global", ["mode"], "rule",
        changed(["mode"], "global", "rule", .modeFromMew)),
    ComposeCase(
        "find-process-mode defaults to strict", "rules: []", ["find-process-mode"], "strict",
        changed(["find-process-mode"], nil, "strict", .defaultProcessLookup)),
    ComposeCase(
        "find-process-mode the subscription sets is kept", "find-process-mode: always", ["find-process-mode"],
        "always", nil),
    ComposeCase(
        "log-level goes to warning", "log-level: debug", ["log-level"], "warning",
        changed(["log-level"], "debug", "warning", .logLevel)),
    ComposeCase(
        "profile stores nothing", "profile: {store-selected: true}", ["profile"],
        "{store-selected: false, store-fake-ip: false}",
        changed(
            ["profile"], "store-selected: true", "{store-selected: false, store-fake-ip: false}", .selectionKeptByMew)),
    ComposeCase(
        "without geo-auto-update it is turned on", "rules: []", ["geo-auto-update"], "true",
        changed(["geo-auto-update"], nil, "true", .defaultGeoUpdate)),
    ComposeCase(
        "geo-auto-update the subscription sets is kept", "geo-auto-update: false", ["geo-auto-update"], "false", nil),
    ComposeCase(
        "with neither geo key the interval is a week", "rules: []", ["geo-update-interval"], "168",
        changed(["geo-update-interval"], nil, "168", .defaultGeoUpdate)),
    ComposeCase(
        "with geo-auto-update off the interval is left to the core", "geo-auto-update: false", ["geo-update-interval"],
        nil, nil),
    ComposeCase(
        "with geo-auto-update on the interval is left to the core", "geo-auto-update: true", ["geo-update-interval"],
        nil, nil),
    ComposeCase(
        "without geo-auto-update it is turned on even beside an interval", "geo-update-interval: 24",
        ["geo-auto-update"],
        "true", changed(["geo-auto-update"], nil, "true", .defaultGeoUpdate)),
    ComposeCase(
        "geo-update-interval the subscription sets is kept", "geo-update-interval: 24", ["geo-update-interval"], "24",
        nil),
    ComposeCase(
        "dns listens nowhere else", "dns: {enable: true, listen: 0.0.0.0:53, enhanced-mode: fake-ip}",
        ["dns", "listen"], "127.0.0.1:0", changed(["dns", "listen"], "0.0.0.0:53", "127.0.0.1:0", .noDNSServer)),
    ComposeCase(
        "dns keeps its other keys", "dns: {enable: true, listen: 0.0.0.0:53, enhanced-mode: fake-ip}",
        ["dns", "enhanced-mode"], "fake-ip", nil),
    ComposeCase("no dns adds no dns", "rules: []", ["dns"], nil, nil),
    ComposeCase(
        "tun goes off", "tun: {enable: true, stack: system, route-exclude-address: [10.0.0.0/8]}", ["tun", "enable"],
        "false", changed(["tun", "enable"], "true", "false", .tunOff)),
    ComposeCase(
        "tun keeps its other keys", "tun: {enable: true, stack: system, route-exclude-address: [10.0.0.0/8]}",
        ["tun", "route-exclude-address"], "[10.0.0.0/8]", nil),
    ComposeCase(
        "no tun is written off", "rules: []", ["tun"], "{enable: false}",
        changed(["tun"], nil, "{enable: false}", .tunOff)),
    ComposeCase(
        "an http proxy provider caches in the subscription's folder",
        "proxy-providers:\n  sub: {type: http, url: https://example.com/sub.yaml, path: ../../../etc/sub.yaml}",
        ["proxy-providers", "sub", "path"], "profiles/sub1/proxy-providers-77a7d4bfe0bfaa22.cache",
        changed(
            ["proxy-providers", "sub", "path"], "../../../etc/sub.yaml",
            "profiles/sub1/proxy-providers-77a7d4bfe0bfaa22.cache", .providerCache)),
    ComposeCase(
        "an http rule provider without a path gets one",
        "rule-providers:\n  reject: {type: http, behavior: domain, url: https://example.com/reject.txt}",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], nil, "profiles/sub1/rule-providers-9e204b130d20c023.cache",
            .providerCache)),
    ComposeCase(
        "a provider's type may come from a merge key",
        "base: &base {type: http, interval: 3600}\nrule-providers:\n  reject: {<<: *base, url: https://example.com/reject.txt}",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], nil, "profiles/sub1/rule-providers-9e204b130d20c023.cache",
            .providerCache)),
    ComposeCase(
        "a path from a merge key is reported as the original",
        "base: &base {type: http, path: ./shared.yaml}\nrule-providers:\n  reject: {<<: *base, url: https://example.com/reject.txt}",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], "./shared.yaml",
            "profiles/sub1/rule-providers-9e204b130d20c023.cache", .providerCache)),
    ComposeCase(
        "an inline provider passes through", "proxy-providers:\n  mine: {type: inline, payload: []}",
        ["proxy-providers", "mine", "path"], nil, nil),
    ComposeCase(
        "a root merge cannot hide dns.listen",
        "base: &b {dns: {enable: true, listen: 0.0.0.0:1053}, ntp: {enable: true, write-to-system: true}}\n<<: *b",
        ["dns", "listen"], "127.0.0.1:0", changed(["dns", "listen"], "0.0.0.0:1053", "127.0.0.1:0", .noDNSServer)),
    ComposeCase(
        "a root merge cannot hide ntp.write-to-system",
        "base: &b {dns: {enable: true, listen: 0.0.0.0:1053}, ntp: {enable: true, write-to-system: true}}\n<<: *b",
        ["ntp", "write-to-system"], "false",
        changed(["ntp", "write-to-system"], "true", "false", .keepSystemClock)),
    ComposeCase(
        "a merge inside dns is reported as the original", "d: &d {listen: 0.0.0.0:53}\ndns: {<<: *d, enable: true}",
        ["dns", "listen"], "127.0.0.1:0", changed(["dns", "listen"], "0.0.0.0:53", "127.0.0.1:0", .noDNSServer)),
    ComposeCase(
        "a root merge cannot hide an http provider",
        "base: &b {rule-providers: {reject: {type: http, behavior: domain, url: https://example.com/reject.txt}}}\n<<: *b",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], nil, "profiles/sub1/rule-providers-9e204b130d20c023.cache",
            .providerCache)),
    ComposeCase(
        "a merge inside a provider section cannot hide an http provider",
        "rps: &rps {reject: {type: http, behavior: domain, url: https://example.com/reject.txt}}\nrule-providers: {<<: *rps}",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], nil, "profiles/sub1/rule-providers-9e204b130d20c023.cache",
            .providerCache)),
    ComposeCase(
        "a merge source that merges again cannot hide dns.listen",
        "inner: &i {dns: {enable: true, listen: 0.0.0.0:53}, find-process-mode: always}\nbase: &b {<<: *i, log-level: debug}\n<<: *b",
        ["dns", "listen"], "127.0.0.1:0", changed(["dns", "listen"], "0.0.0.0:53", "127.0.0.1:0", .noDNSServer)),
    ComposeCase(
        "a merge source that merges again keeps find-process-mode",
        "inner: &i {dns: {enable: true, listen: 0.0.0.0:53}, find-process-mode: always}\nbase: &b {<<: *i, log-level: debug}\n<<: *b",
        ["find-process-mode"], "always", nil),
    ComposeCase(
        "a provider section merging a list of aliases cannot hide an http provider",
        "a: &a {reject: {type: http, behavior: domain, url: https://example.com/reject.txt}}\nb: &b {mine: {type: inline, payload: []}}\nrule-providers: {<<: [*a, *b]}",
        ["rule-providers", "reject", "path"], "profiles/sub1/rule-providers-9e204b130d20c023.cache",
        changed(
            ["rule-providers", "reject", "path"], nil, "profiles/sub1/rule-providers-9e204b130d20c023.cache",
            .providerCache)),
    ComposeCase(
        "find-process-mode from a root merge is kept", "base: &b {find-process-mode: always}\n<<: *b",
        ["find-process-mode"], "always", nil),
    ComposeCase(
        "geo-auto-update from a root merge is kept", "base: &b {geo-auto-update: false}\n<<: *b",
        ["geo-auto-update"], "false", nil),
    ComposeCase(
        "geo-auto-update from a root merge leaves the interval to the core",
        "base: &b {geo-auto-update: false}\n<<: *b", ["geo-update-interval"], nil, nil),
    ComposeCase(
        "an explicit key wins over a root merge",
        "base: &b {find-process-mode: always}\nfind-process-mode: off\n<<: *b",
        ["find-process-mode"], "off", nil),
    ComposeCase(
        "an earlier merge source wins",
        "a: &a {find-process-mode: always}\nb: &b {find-process-mode: off}\n<<: [*b, *a]", ["find-process-mode"], "off",
        nil),
    ComposeCase("ipv6 passes through", "ipv6: true", ["ipv6"], "true", nil),
    ComposeCase("hosts pass through", "hosts: {router.lan: 192.168.1.1}", ["hosts", "router.lan"], "192.168.1.1", nil),
    ComposeCase(
        "geox-url passes through", "geox-url: {geoip: https://example.com/geoip.dat}", ["geox-url", "geoip"],
        "https://example.com/geoip.dat", nil),
    ComposeCase("interface-name passes through", "interface-name: en0", ["interface-name"], "en0", nil),
    ComposeCase(
        "rules pass through", "rules: [DOMAIN,a.com,DIRECT, MATCH,DIRECT]", ["rules"],
        "[DOMAIN,a.com,DIRECT, MATCH,DIRECT]", nil),
]

struct ProfileComposerTests {
    @Test(arguments: cases)
    func composesEachKey(_ testCase: ComposeCase) throws {
        let config = try compose(testCase.yaml)
        let output = value(at: testCase.keyPath, in: try document(config))
        let expected = try testCase.expected.map { try #require(try Yams.compose(yaml: $0)) }
        #expect(output == expected)
        #expect(config.overrides.filter { $0.keyPath == testCase.keyPath } == testCase.override.map { [$0] } ?? [])
    }

    @Test func standbyRoutesEverythingDirectUnderTheSameRules() throws {
        let config = try ProfileComposer.standby(settings: settings)
        let root = try document(config)
        #expect(root["rules"] == ["MATCH,DIRECT"])
        #expect(root["proxies"] == nil)
        #expect(root["mixed-port"]?.int == 7899)
        #expect(root["external-controller"]?.string == "127.0.0.1:9091")
        #expect(root["bind-address"]?.string == "127.0.0.1")
        #expect(root["mode"]?.string == "rule")
        #expect(config.overrides.contains { $0.keyPath == ["tun"] && $0.reason == .tunOff })
    }

    @Test func namesThatYAML11ReadsAsBooleansStayStrings() throws {
        let yaml = """
            proxies:
              - {name: on, type: socks5, server: 127.0.0.1, port: 1080}
              - {name: 'yes', type: socks5, server: 127.0.0.1, port: 1081}
            proxy-groups:
              - {name: 'on', type: select, proxies: [on, 'yes', no]}
            rules:
              - MATCH,on
            """
        let config = try compose(yaml)
        let text = String(decoding: config.yaml, as: UTF8.self)
        #expect(text.contains("- name: on\n"))
        #expect(text.contains("- name: 'yes'\n"))
        #expect(text.contains("- name: 'on'\n"))
        let input = try #require(try Yams.compose(yaml: yaml))
        let output = try document(config)
        for key in ["proxies", "proxy-groups", "rules"] { #expect(output[key] == input[key]) }
        #expect(output["proxies"]?[0]?["name"]?.string == "on")
        #expect(output["proxy-groups"]?[0]?["proxies"]?[2]?.string == "no")
    }

    @Test func cachesFollowTheProviderNotItsPosition() throws {
        let first = try compose(
            """
            proxy-providers:
              airport: {type: http, url: https://example.com/a}
              other: {type: http, url: https://example.com/b}
            """)
        let swapped = try compose(
            """
            proxy-providers:
              other: {type: http, url: https://example.com/a}
              airport: {type: http, url: https://example.com/b}
            """)
        let firstProviders = try #require(try document(first)["proxy-providers"])
        #expect(keys(firstProviders) == ["airport", "other"])
        #expect(firstProviders["airport"]?["path"]?.string == "profiles/sub1/proxy-providers-f5d67687ba817eb8.cache")
        let swappedProviders = try #require(try document(swapped)["proxy-providers"])
        #expect(keys(swappedProviders) == ["other", "airport"])
        // Re-pointed at another URL, the same name gets another cache.
        #expect(swappedProviders["airport"]?["path"]?.string == "profiles/sub1/proxy-providers-d1022afe9172e46c.cache")
        #expect(swappedProviders["other"]?["path"]?.string == "profiles/sub1/proxy-providers-284c60a08ed46735.cache")
    }

    @Test(arguments: [
        ("a: [", ProfileComposerError.notYAML(problem: "did not find expected node content", line: 2)),
        ("- a\n- b", .rootNotMapping),
        ("", .rootNotMapping),
        ("a: 1\nb:\n  c: 1\n  c: 2", .duplicateKey(path: ["c"], line: 3)),
        ("a:\n  1: x\n  \"1\": y", .duplicateKey(path: ["a", "1"], line: 3)),
        // Yams gives a line only for the duplicate that sorts first by name, so `a` (line 3) is
        // reported although `z` (line 1) comes earlier; the key and line are still a real pair.
        ("z: 1\nz: 2\na: 1\na: 2", .duplicateKey(path: ["a"], line: 3)),
        ("? [a, b]\n: c", .nonStringKey(path: [])),
        (
            "rule-providers:\n  local: {type: file, behavior: domain, path: ./rules/local.yaml}",
            .fileProvider(section: "rule-providers", name: "local")
        ),
        (
            "base: &b {rule-providers: {local: {type: file, behavior: domain, path: ./local.yaml}}}\n<<: *b",
            .fileProvider(section: "rule-providers", name: "local")
        ),
        (
            """
            a: &a {reject: {type: http, behavior: domain, url: https://example.com/reject.txt}}
            b: &b {local: {type: file, behavior: domain, path: ./local.yaml}}
            rule-providers: {<<: [*a, *b]}
            """,
            .fileProvider(section: "rule-providers", name: "local")
        ),
        ("<<: 3", .invalidMerge(path: [])),
        ("rule-providers: {<<: [1]}", .invalidMerge(path: ["rule-providers"])),
        ("a: !foo bar", .unsupportedTag(path: ["a"])),
        ("a: ! 123", .unsupportedTag(path: ["a"])),
        ("a: !!binary aGk=", .unsupportedTag(path: ["a"])),
        ("a: !!timestamp 2001-12-14", .unsupportedTag(path: ["a"])),
        ("a: !!int 123", .unsupportedTag(path: ["a"])),
        ("a: !!int \"123\"", .unsupportedTag(path: ["a"])),
        ("a: !!int 0b101", .unsupportedTag(path: ["a"])),
        ("a: !!int 1_0", .unsupportedTag(path: ["a"])),
        ("a: !!int 99999999999999999999", .unsupportedTag(path: ["a"])),
        ("a: !!float 1", .unsupportedTag(path: ["a"])),
        ("a: !!float '1.5'", .unsupportedTag(path: ["a"])),
        ("a: !!bool true", .unsupportedTag(path: ["a"])),
        ("a: !!bool \"true\"", .unsupportedTag(path: ["a"])),
        ("a: !!null ~", .unsupportedTag(path: ["a"])),
        ("a: !!null \"\"", .unsupportedTag(path: ["a"])),
        ("m:\n  !!int 1: x", .unsupportedTag(path: ["m", "1"])),
        ("p: !!set {x: null}", .unsupportedTag(path: ["p"])),
        ("list:\n  - !foo 1", .unsupportedTag(path: ["list", "0"])),
        ("b: &b {k: 1}\n!!merge \"<<\": *b", .unsupportedTag(path: ["<<"])),
    ])
    func rejects(_ yaml: String, _ error: ProfileComposerError) {
        #expect(throws: error) { try compose(yaml) }
    }

    /// Yams writes scalars without their tags; a `!!str` scalar is quoted so it still reads as
    /// a string, and untagged scalars are written as they were.
    @Test(arguments: [
        ("a: !!str 123", "a: \"123\""),
        ("a: !!str true", "a: \"true\""),
        ("!!str 123: x", "\"123\": x"),
        ("a: [!!str 1, 2]", "- \"1\""),
        ("a: !!str 'kept'", "a: 'kept'"),
        ("a: '123'", "a: '123'"),
        ("a: 123\nb: yes", "b: yes"),
    ])
    func aStringTagStaysAString(_ yaml: String, _ line: String) throws {
        let text = String(decoding: try compose(yaml).yaml, as: UTF8.self)
        #expect(text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == line })
    }

    @Test func aRootMergeKeyIsWrittenOut() throws {
        let config = try compose("base: &b {mode: global, log-level: debug}\nipv6: true\n<<: *b\nrules: []")
        #expect(keys(try document(config)).prefix(5) == ["base", "ipv6", "mode", "log-level", "rules"])
    }

    /// Nine levels of ten aliases each: a billion nodes once expanded, a few hundred bytes as
    /// text. Rejected after a bounded walk instead of an exponential one.
    @Test(.timeLimit(.minutes(1))) func rejectsAnAliasBomb() {
        var yaml = "l0: &l0 [x, x, x, x, x, x, x, x, x, x]\n"
        for level in 1...9 {
            let aliases = Array(repeating: "*l\(level - 1)", count: 10).joined(separator: ", ")
            yaml += "l\(level): &l\(level) [\(aliases)]\n"
        }
        #expect(throws: ProfileComposerError.tooLarge(limit: 2_000_000)) { try compose(yaml) }
    }

    @Test func rejectsTextThatIsNotUTF8() {
        #expect(throws: ProfileComposerError.notYAML(problem: "not UTF-8 text", line: nil)) {
            try ProfileComposer.compose(subscription: Data([0xff, 0xfe, 0x00]), profileID: "sub1", settings: settings)
        }
    }

    @Test(arguments: ["", "..", "a/b", "a.b", "订阅", "a b"])
    func rejectsUnsafeProfileIDs(_ id: String) {
        #expect(throws: ProfileComposerError.invalidProfileID(id)) { try compose("rules: []", id: id) }
    }

    @Test func aWholeSubscriptionKeepsItsOrderAndContent() throws {
        let config = try compose(realisticSubscription, id: "7F3A-subscription_1")
        let input = try #require(try Yams.compose(yaml: realisticSubscription))
        let output = try document(config)

        let inputKeys = keys(input)
        #expect(keys(output).filter(inputKeys.contains) == inputKeys)
        for key in ["proxies", "proxy-groups", "rules", "hosts", "sniffer", "geox-url"] {
            #expect(output[key] == input[key], "\(key) changed")
        }
        #expect(keys(output["dns"]) == keys(input["dns"]))
        #expect(keys(output["rule-providers"]) == ["reject", "direct", "proxy"])
        #expect(output["proxies"]?[0]?["name"]?.string == "🇭🇰 香港 01")
        #expect(
            output["rule-providers"]?["direct"]?["path"]?.string?.hasPrefix("profiles/7F3A-subscription_1/") == true)

        // Every override is a key Mew owns; the subscription's own content is never listed.
        let roots = Set(config.overrides.compactMap(\.keyPath.first))
        #expect(roots.isDisjoint(with: ["proxies", "proxy-groups", "rules", "hosts", "sniffer", "ipv6", "secret"]))
        #expect(config.overrides.contains(changed(["allow-lan"], "true", "false", .loopbackOnly)))
        #expect(!config.overrides.contains { $0.keyPath == ["find-process-mode"] })
        #expect(config.usesFakeIP)
    }

    @Test func detectsFakeIPOnlyWhenDNSEnabledWithFakeIPMode() throws {
        #expect(try !ProfileComposer.standby(settings: settings).usesFakeIP)
        #expect(try !compose("dns: {enable: false, enhanced-mode: fake-ip}").usesFakeIP)
        #expect(try !compose("dns: {enable: true, enhanced-mode: redir-host}").usesFakeIP)
        #expect(try !compose("dns: {enhanced-mode: fake-ip}").usesFakeIP)
        #expect(try compose("dns: {enable: true, enhanced-mode: fake-ip}").usesFakeIP)
        #expect(try compose("DNS: {Enable: \"true\", Enhanced-Mode: FAKE-IP}").usesFakeIP)
        #expect(try !compose("DNS: {Enable: \"false\", Enhanced-Mode: fake-ip}").usesFakeIP)
        #expect(
            try compose("d: &d {enhanced-mode: fake-ip}\ndns: {<<: *d, enable: true}").usesFakeIP
        )
    }
}

/// A made-up subscription in the shape airports publish: no real servers or credentials.
let realisticSubscription = """
    mixed-port: 7890
    allow-lan: true
    bind-address: '*'
    mode: rule
    log-level: info
    ipv6: false
    secret: ''
    external-controller: 0.0.0.0:9090
    external-ui: ui
    find-process-mode: off
    unified-delay: true
    tcp-concurrent: true
    geodata-mode: true
    geox-url:
      geoip: https://example.com/geo/geoip.dat
      geosite: https://example.com/geo/geosite.dat
      mmdb: https://example.com/geo/country.mmdb
    hosts:
      router.lan: 192.168.1.1
    profile:
      store-selected: true
    ntp:
      enable: true
      write-to-system: false
      server: time.apple.com
      port: 123
    sniffer:
      enable: true
      sniff:
        TLS: {ports: [443, 8443]}
        HTTP: {ports: [80, 8080-8880], override-destination: true}
    tun:
      enable: true
      stack: mixed
      auto-route: true
      route-exclude-address: [192.168.0.0/16, fd00::/8]
    dns:
      enable: true
      listen: 0.0.0.0:1053
      ipv6: false
      enhanced-mode: fake-ip
      fake-ip-range: 198.18.0.1/16
      fake-ip-filter: ['*.lan', '+.local', time.*.com]
      default-nameserver: [223.5.5.5, 119.29.29.29]
      nameserver: [https://doh.pub/dns-query, https://dns.alidns.com/dns-query]
      nameserver-policy:
        'geosite:cn': [223.5.5.5]
    proxies:
      - name: "🇭🇰 香港 01"
        type: ss
        server: hk.example.com
        port: 8388
        cipher: aes-128-gcm
        password: not-a-real-password
        udp: true
      - name: "🇯🇵 日本 01"
        type: trojan
        server: jp.example.com
        port: 443
        password: not-a-real-password
        sni: jp.example.com
        skip-cert-verify: false
      - name: "🇺🇸 美国 01"
        type: vmess
        server: 192.0.2.10
        port: 443
        uuid: 00000000-0000-4000-8000-000000000000
        alterId: 0
        cipher: auto
        tls: true
        network: ws
        ws-opts:
          path: /ray
          headers: {Host: us.example.com}
      - {name: on, type: socks5, server: 198.51.100.1, port: 1080}
    proxy-groups:
      - name: 节点选择
        type: select
        proxies: [自动选择, "🇭🇰 香港 01", "🇯🇵 日本 01", "🇺🇸 美国 01", on, DIRECT]
      - name: 自动选择
        type: url-test
        url: https://www.gstatic.com/generate_204
        interval: 300
        tolerance: 50
        proxies: ["🇭🇰 香港 01", "🇯🇵 日本 01", "🇺🇸 美国 01"]
      - name: 'off'
        type: fallback
        url: https://www.gstatic.com/generate_204
        interval: 300
        proxies: ["🇯🇵 日本 01", "🇺🇸 美国 01"]
    rule-anchor: &rule
      type: http
      interval: 86400
    rule-providers:
      reject:
        <<: *rule
        behavior: domain
        url: https://example.com/rules/reject.txt
        path: ./ruleset/reject.yaml
      direct:
        <<: *rule
        behavior: domain
        url: https://example.com/rules/direct.txt
        path: ./ruleset/direct.yaml
      proxy:
        type: http
        behavior: classical
        format: text
        url: https://example.com/rules/proxy.list
        path: ./ruleset/proxy.list
        interval: 86400
    rules:
      - RULE-SET,reject,REJECT
      - DOMAIN-SUFFIX,local,DIRECT
      - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
      - RULE-SET,direct,DIRECT
      - RULE-SET,proxy,节点选择
      - GEOSITE,cn,DIRECT
      - GEOIP,CN,DIRECT,no-resolve
      - DOMAIN,on.example.com,on
      - MATCH,节点选择
    """
