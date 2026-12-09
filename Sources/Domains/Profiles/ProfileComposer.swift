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
        if let tunSettings = settings.tun, tunSettings.enabled {
            try applyTUN(tunSettings)
        } else {
            if let existingDNS = Self.mergedCaseInsensitive("dns", in: root), existingDNS.mapping != nil {
                try ensureMapping("dns", reason: .noDNSServer)
                try writeCaseInsensitive("listen", in: "dns", "127.0.0.1:0", .noDNSServer)
            }
            // The rest of the subscription's TUN keys, such as route-exclude-address, pass through.
            if let existingTUN = Self.mergedCaseInsensitive("tun", in: root), existingTUN.mapping != nil {
                try ensureMapping("tun", reason: .tunOff)
                try writeCaseInsensitive("enable", in: "tun", "false", .tunOff)
            } else {
                try writeCaseInsensitive("tun", .flow(["enable": "false"]), .tunOff)
            }
        }
    }

    private mutating func applyTUN(_ tunSettings: TUNSettings) throws(ProfileComposerError) {
        if let interfaceName = Self.mergedCaseInsensitive("interface-name", in: root),
            !Self.isNullScalar(interfaceName),
            !(interfaceName.string?.isEmpty ?? false)
        {
            try writeCaseInsensitive("interface-name", .empty, .tunOn)
        }

        // DNS defaults required for TUN: respect subscription choices, fill only what is missing.
        try ensureMapping("dns", reason: .tunDefaults)
        if let dns = root["dns"], Self.boolValue(Self.mergedCaseInsensitive("enable", in: dns)) != true {
            try writeCaseInsensitive("enable", in: "dns", "true", .tunDefaults)
        }
        try writeCaseInsensitive("listen", in: "dns", "127.0.0.1:0", .noDNSServer)
        if let dns = root["dns"], Self.isUnsetStringScalar(Self.mergedCaseInsensitive("enhanced-mode", in: dns)) {
            try writeCaseInsensitive("enhanced-mode", in: "dns", "fake-ip", .tunDefaults)
        }
        if let dns = root["dns"] {
            let effectiveMode = Self.mergedCaseInsensitive("enhanced-mode", in: dns)?.string?.lowercased()
            if effectiveMode == "fake-ip",
                Self.isUnsetStringScalar(Self.mergedCaseInsensitive("fake-ip-range", in: dns))
            {
                try writeCaseInsensitive("fake-ip-range", in: "dns", "198.18.0.1/16", .tunDefaults)
            }
            if Self.isEmptyStringSequence(Self.mergedCaseInsensitive("nameserver", in: dns)) {
                try writeCaseInsensitive(
                    "nameserver", in: "dns", .flowSequence(["223.5.5.5", "119.29.29.29"]), .tunDefaults
                )
            }
        }

        // Kernel-managed TUN keys: mihomo owns utun creation and routing; Mew never builds route tables.
        try ensureMapping("tun", reason: .tunOn)
        try writeCaseInsensitive("enable", in: "tun", "true", .tunOn)
        if let tun = root["tun"], Self.isUnsetStringScalar(Self.mergedCaseInsensitive("stack", in: tun)) {
            try writeCaseInsensitive("stack", in: "tun", "gvisor", .tunDefaults)
        }
        try writeCaseInsensitive("auto-route", in: "tun", "true", .tunOn)
        try writeCaseInsensitive("auto-detect-interface", in: "tun", "true", .tunOn)
        if let tun = root["tun"] {
            let existingHijackNode = Self.mergedCaseInsensitive("dns-hijack", in: tun)
            let existingHijack = Self.extractStringList(existingHijackNode)
            var seenHijack = Set(existingHijack.map { $0.lowercased() })
            var mergedHijack = existingHijack
            var needsHijackWrite = Self.isEmptyStringSequence(existingHijackNode)
            for required in ["any:53", "tcp://any:53"] {
                if seenHijack.insert(required).inserted {
                    mergedHijack.append(required)
                    needsHijackWrite = true
                }
            }
            if needsHijackWrite {
                try writeCaseInsensitive(
                    "dns-hijack", in: "tun", .flowSequence(mergedHijack), .tunDefaults
                )
            }
        }
        if !tunSettings.routeExcludeAddresses.isEmpty, let tun = root["tun"] {
            let existingNode = Self.mergedCaseInsensitive("route-exclude-address", in: tun)
            let existingEntries = Self.extractStringList(existingNode)
            var seen = Set(existingEntries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            var mergedEntries = existingEntries
            var appendedAny = false
            for candidate in tunSettings.routeExcludeAddresses {
                let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if seen.insert(trimmed.lowercased()).inserted {
                    mergedEntries.append(trimmed)
                    appendedAny = true
                }
            }
            if appendedAny {
                try writeCaseInsensitive(
                    "route-exclude-address", in: "tun", .flowSequence(mergedEntries), .tunBypassRoutes
                )
            }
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

    /// Ensures `canonicalKey` exists in `root` as a mapping. Any case-variant mapping (e.g. `DNS:`)
    /// is canonicalized in place so lowercase writes never leave a conflicting twin key behind.
    /// Non-mapping values (e.g. `tun: false` or `dns: null`) are replaced and recorded as an override.
    private mutating func ensureMapping(
        _ canonicalKey: String, reason: OverrideReason
    ) throws(ProfileComposerError) {
        if let existing = Self.mergedCaseInsensitive(canonicalKey, in: root) {
            if existing.mapping != nil {
                Self.setCaseInsensitiveKey(canonicalKey, to: existing, in: &root)
            } else {
                let emptyMapping = Node([(Node, Node)]())
                Self.setCaseInsensitiveKey(canonicalKey, to: emptyMapping, in: &root)
                try record([canonicalKey], existing, emptyMapping, reason)
            }
        } else {
            root[canonicalKey] = Node([(Node, Node)]())
        }
    }

    private mutating func writeCaseInsensitive(
        _ canonicalKey: String, _ value: Node, _ reason: OverrideReason
    ) throws(ProfileComposerError) {
        let original = Self.mergedCaseInsensitive(canonicalKey, in: root)
        Self.setCaseInsensitiveKey(canonicalKey, to: value, in: &root)
        try record([canonicalKey], original, value, reason)
    }

    private mutating func writeCaseInsensitive(
        _ canonicalKey: String, in parent: String, _ value: Node, _ reason: OverrideReason
    ) throws(ProfileComposerError) {
        guard var mapping = root[parent] else { return }
        let original = Self.mergedCaseInsensitive(canonicalKey, in: mapping)
        Self.setCaseInsensitiveKey(canonicalKey, to: value, in: &mapping)
        root[parent] = mapping
        try record([parent, canonicalKey], original, value, reason)
    }

    /// Replaces any direct key matching `canonicalKey` case-insensitively in place (collapsing
    /// any case-variant duplicates), or appends `(canonicalKey, value)` if absent.
    private static func setCaseInsensitiveKey(
        _ canonicalKey: String, to value: Node, in mappingNode: inout Node
    ) {
        guard let mapping = mappingNode.mapping else { return }
        let target = canonicalKey.lowercased()
        var updated: [(Node, Node)] = []
        var replaced = false
        for pair in mapping {
            if !SubscriptionDocument.isMergeKey(pair.key),
                let name = pair.key.string,
                name.lowercased() == target
            {
                if !replaced {
                    updated.append((Node(canonicalKey), value))
                    replaced = true
                }
            } else {
                updated.append(pair)
            }
        }
        if !replaced {
            updated.append((Node(canonicalKey), value))
        }
        mappingNode = Node(updated, mapping.tag, mapping.style)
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

    private static func isUnsetStringScalar(_ node: Node?) -> Bool {
        guard let node else { return true }
        if isNullScalar(node) { return true }
        guard let string = node.string else { return true }
        return string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isEmptyStringSequence(_ node: Node?) -> Bool {
        guard let node, !isNullScalar(node) else { return true }
        guard let sequence = node.sequence else { return true }
        return !sequence.contains { item in
            guard let text = item.string else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func extractStringList(_ node: Node?) -> [String] {
        guard let node, !isNullScalar(node) else { return [] }
        if let sequence = node.sequence {
            return sequence.compactMap { item -> String? in
                guard let text = item.string else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
        if let scalar = node.string {
            let trimmed = scalar.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        }
        return []
    }

    private static func isNullScalar(_ node: Node?) -> Bool {
        guard let node else { return false }
        if Tag.Name(rawValue: node.tag.rawValue) == .null { return true }
        guard case .scalar(let scalar) = node, scalar.style == .plain || scalar.style == .any else { return false }
        return scalar.string.isEmpty || scalar.string == "~" || scalar.string.lowercased() == "null"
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

    /// A sequence Mew writes, on one line so it reads the same in the YAML and in an override.
    fileprivate static func flowSequence(_ values: [String]) -> Node {
        Node(values.map { Node($0) }, .implicit, .flow)
    }
}
