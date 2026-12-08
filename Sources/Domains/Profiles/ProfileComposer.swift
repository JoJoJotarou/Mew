import CryptoKit
import Foundation
import Yams

/// Builds the core's runtime configuration: the subscription as written, with Mew's own
/// keys on top. Works on YAML nodes, never Swift dictionaries, so key and node order and
/// names such as `on` survive.
public enum ProfileComposer {
    /// Composes a subscription. `profileID` names the subscription's folder under the core's
    /// home, where its providers keep their caches.
    public static func compose(
        subscription: Data, profileID: String, settings: ComposerSettings
    ) throws(ProfileComposerError) -> RuntimeConfig {
        guard isSafeProfileID(profileID) else { throw .invalidProfileID(profileID) }
        let document = try SubscriptionDocument.parse(subscription)
        var composition = Composition(root: try SubscriptionDocument.expandingMerges(document, at: []))
        try composition.rewriteProviders(folder: "profiles/\(profileID)")
        try composition.applySettings(settings)
        return try composition.output()
    }

    /// The configuration before there is any subscription: direct for everything.
    public static func standby(settings: ComposerSettings) throws(ProfileComposerError) -> RuntimeConfig {
        var composition = Composition(root: ["rules": ["MATCH,DIRECT"]])
        try composition.applySettings(settings)
        return try composition.output()
    }

    /// Whether `profileID` is a safe folder name: ASCII letters, digits, `-` and `_`.
    public static func isSafeProfileID(_ profileID: String) -> Bool {
        !profileID.isEmpty
            && profileID.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
            }
    }
}

private struct Composition {
    var root: Node
    var overrides: [Override] = []

    mutating func applySettings(_ settings: ComposerSettings) throws(ProfileComposerError) {
        for key in ["port", "socks-port", "redir-port", "tproxy-port"] {
            try write(key, 0, .listenOnMewPort)
        }
        try write("mixed-port", Node(String(settings.mixedPort)), .listenOnMewPort)
        try write("external-controller", Node("127.0.0.1:\(settings.controllerPort)"), .controllerOnLoopback)
        for key in [
            "external-controller-tls", "external-controller-unix", "external-controller-pipe", "external-ui",
            "external-ui-url",
        ] {
            try write(key, .empty, .noOtherController)
        }
        try write("listeners", Node([Node]()), .noExtraInbound)
        try write("tunnels", Node([Node]()), .noExtraInbound)
        try write("ss-config", .empty, .noExtraInbound)
        try write("vmess-config", .empty, .noExtraInbound)
        try write("tuic-server", .flow(["enable": "false"]), .noExtraInbound)
        if root["ntp"]?.mapping != nil {
            try write("write-to-system", in: "ntp", "false", .keepSystemClock)
        }
        try write("allow-lan", "false", .loopbackOnly)
        try write("bind-address", "127.0.0.1", .loopbackOnly)
        try write("authentication", Node([Node]()), .noSubscriptionAuthentication)
        try write("skip-auth-prefixes", Node([Node]()), .noSubscriptionAuthentication)
        try write("mode", Node(settings.mode.rawValue), .modeFromMew)
        if root["find-process-mode"] == nil { try write("find-process-mode", "strict", .defaultProcessLookup) }
        try write("log-level", "warning", .logLevel)
        try write("profile", .flow(["store-selected": "false", "store-fake-ip": "false"]), .selectionKeptByMew)
        // Without geo-auto-update Mew turns it on, even beside the subscription's own interval;
        // only when neither key is set does it add a weekly interval. A subscription that sets
        // geo-auto-update either way keeps the core's own interval.
        if root["geo-auto-update"] == nil {
            try write("geo-auto-update", "true", .defaultGeoUpdate)
            if root["geo-update-interval"] == nil { try write("geo-update-interval", 168, .defaultGeoUpdate) }
        }
        if root["dns"]?.mapping != nil {
            try write("listen", in: "dns", "127.0.0.1:0", .noDNSServer)
        }
        // The rest of the subscription's TUN keys, such as route-exclude-address, pass through.
        if root["tun"]?.mapping != nil {
            try write("enable", in: "tun", "false", .tunOff)
        } else {
            try write("tun", .flow(["enable": "false"]), .tunOff)
        }
    }

    /// Points every `type: http` provider's cache inside `folder`, named after the provider's
    /// name and URL: a reordered or re-pointed provider must not start on another one's nodes,
    /// and no name or URL can steer the path out of the folder. Provider order is kept.
    mutating func rewriteProviders(folder: String) throws(ProfileComposerError) {
        for section in ["proxy-providers", "rule-providers"] {
            guard let written = root[section], written.mapping != nil else { continue }
            var providers = try SubscriptionDocument.expandingMerges(written, at: [section])
            guard let names = providers.mapping?.keys else { continue }
            for nameNode in names {
                let name = nameNode.string ?? ""
                guard var provider = providers[nameNode], provider.mapping != nil else { continue }
                switch Self.merged("type", in: provider)?.string {
                case "http":
                    let url = Self.merged("url", in: provider)?.string ?? ""
                    let path = Node("\(folder)/\(section)-\(Self.digest(name + "\n" + url)).cache")
                    let original = Self.merged("path", in: provider)
                    provider["path"] = path
                    providers[nameNode] = provider
                    try record([section, name, "path"], original, path, .providerCache)
                case "file":
                    throw .fileProvider(section: section, name: name)
                default:
                    continue
                }
            }
            root[section] = providers
        }
    }

    func output() throws(ProfileComposerError) -> RuntimeConfig {
        RuntimeConfig(yaml: Data(try Self.serialize(root).utf8), overrides: overrides, usesFakeIP: usesFakeIP)
    }

    private var usesFakeIP: Bool {
        guard let dns = Self.mergedCaseInsensitive("dns", in: root), dns.mapping != nil else { return false }
        let enabled = Self.boolValue(Self.mergedCaseInsensitive("enable", in: dns)) ?? false
        let mode = Self.mergedCaseInsensitive("enhanced-mode", in: dns)?.string?.lowercased()
        return enabled && mode == "fake-ip"
    }

    private mutating func write(
        _ key: String, _ value: Node, _ reason: OverrideReason
    ) throws(ProfileComposerError) {
        let original = root[key]
        root[key] = value
        try record([key], original, value, reason)
    }

    private mutating func write(
        _ key: String, in parent: String, _ value: Node, _ reason: OverrideReason
    ) throws(ProfileComposerError) {
        guard var mapping = root[parent] else { return }
        let original = Self.merged(key, in: mapping)
        mapping[key] = value
        root[parent] = mapping
        try record([parent, key], original, value, reason)
    }

    private mutating func record(
        _ keyPath: [String], _ original: Node?, _ written: Node, _ reason: OverrideReason
    ) throws(ProfileComposerError) {
        guard original != written else { return }
        let shown: OriginalValue =
            if let original {
                Self.mayHoldCredentials.contains(keyPath) ? .withheld : .value(try Self.text(original))
            } else {
                .absent
            }
        overrides.append(Override(keyPath: keyPath, original: shown, written: try Self.text(written), reason: reason))
    }

    /// Inbound users and passwords live under these keys, and a dashboard URL may carry a token.
    private static let mayHoldCredentials: Set<[String]> = [
        ["authentication"], ["listeners"], ["tunnels"], ["ss-config"], ["vmess-config"], ["tuic-server"],
        ["external-ui-url"],
    ]

    private static func text(_ node: Node) throws(ProfileComposerError) -> String {
        if let scalar = node.scalar { return scalar.string }
        return try serialize(node).trimmingCharacters(in: .newlines)
    }

    private static func serialize(_ node: Node) throws(ProfileComposerError) -> String {
        do {
            // Unlimited width keeps long rules on one line; unicode keeps node names readable.
            return try Yams.serialize(node: node, width: -1, allowUnicode: true)
        } catch {
            throw .unserializable(problem: String(describing: error))
        }
    }

    /// A provider's value for `key`, following YAML merge keys (`<<: *base`), which
    /// subscriptions use to share `type` and `interval` among providers.
    private static func merged(_ key: String, in node: Node) -> Node? {
        guard let mapping = node.mapping else { return nil }
        if let value = mapping[key] { return value }
        for pair in mapping where SubscriptionDocument.isMergeKey(pair.key) {
            let sources = pair.value.sequence.map(Array.init) ?? [pair.value]
            for source in sources {
                if let value = merged(key, in: source) { return value }
            }
        }
        return nil
    }

    /// Case-insensitive variant of `merged(_:in:)` matching mihomo's mapstructure key matching.
    private static func mergedCaseInsensitive(_ key: String, in node: Node) -> Node? {
        guard let mapping = node.mapping else { return nil }
        let target = key.lowercased()
        for pair in mapping where !SubscriptionDocument.isMergeKey(pair.key) {
            if let name = pair.key.string, name.lowercased() == target {
                return pair.value
            }
        }
        for pair in mapping where SubscriptionDocument.isMergeKey(pair.key) {
            let sources = pair.value.sequence.map(Array.init) ?? [pair.value]
            for source in sources {
                if let value = mergedCaseInsensitive(key, in: source) { return value }
            }
        }
        return nil
    }

    /// Coerces both native YAML booleans and quoted `"true"` / `"false"` scalars like mihomo does.
    private static func boolValue(_ node: Node?) -> Bool? {
        guard let node else { return nil }
        if let flag = node.bool { return flag }
        switch node.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension Node {
    /// An empty string the core reads as unset, quoted so it never reads as null.
    fileprivate static var empty: Node { Node("", Tag(.str), .singleQuoted) }

    /// A mapping Mew writes, on one line so it reads the same in the YAML and in an override.
    fileprivate static func flow(_ pairs: KeyValuePairs<String, Node>) -> Node {
        Node(pairs.map { (Node($0.key), $0.value) }, .implicit, .flow)
    }
}
