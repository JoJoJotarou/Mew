import Darwin
import Foundation

/// Built-in bypass network presets shared by System Proxy and TUN mode.
public enum BypassPresetID: String, CaseIterable, Codable, Sendable, Identifiable {
    case localhost
    case lan
    case tailscale

    public var id: String { rawValue }

    /// Presets enabled by default for new installations.
    public static let defaultEnabled: Set<Self> = [.localhost, .lan]

    /// IP and CIDR ranges belonging to this preset.
    public var cidrs: [String] {
        switch self {
        case .localhost:
            ["127.0.0.0/8", "::1/128"]
        case .lan:
            ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10"]
        case .tailscale:
            ["100.64.0.0/10", "100.100.100.100/32", "fd7a:115c:a1e0::/48"]
        }
    }

    /// Exact and wildcard domain patterns belonging to this preset.
    public var domains: [String] {
        switch self {
        case .localhost:
            ["localhost", "*.local"]
        case .lan:
            ["*.lan"]
        case .tailscale:
            ["*.ts.net"]
        }
    }

    /// All concrete CIDRs and domain entries included when this preset is active.
    public var allEntries: [String] {
        cidrs + domains
    }
}

/// A validated bypass entry classified by kind.
public enum BypassEntry: Equatable, Sendable {
    case ipOrCIDR(String)
    case domain(String)

    public var rawValue: String {
        switch self {
        case .ipOrCIDR(let value), .domain(let value):
            value
        }
    }
}

/// Validation failure when parsing or adding a custom bypass entry.
public enum BypassEntryValidationError: Error, Equatable, Sendable {
    case empty
    case containsWhitespaceOrControlCharacters
    case invalidFormat
    case limitReached(Int)
}

/// Pure validator and normalizer for IPv4, IPv6, CIDR, exact domain, and wildcard domain bypass entries.
public enum BypassEntryValidator {
    /// Validates and normalizes a raw user-entered bypass rule.
    public static func validate(_ raw: String) -> Result<BypassEntry, BypassEntryValidationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }
        let hasInvalidSpacing = trimmed.unicodeScalars.contains {
            $0.properties.isWhitespace || CharacterSet.controlCharacters.contains($0)
        }
        guard !hasInvalidSpacing else {
            return .failure(.containsWhitespaceOrControlCharacters)
        }

        if trimmed.contains("/") {
            return validateCIDR(trimmed)
        }
        if let ipv4 = canonicalIPv4(trimmed) {
            return .success(.ipOrCIDR(ipv4))
        }
        if let ipv6 = canonicalIPv6(trimmed) {
            return .success(.ipOrCIDR(ipv6))
        }
        if let domain = normalizedDomain(trimmed) {
            return .success(.domain(domain))
        }
        return .failure(.invalidFormat)
    }

    static func canonicalIPv4(_ address: String) -> String? {
        var addr = in_addr()
        guard address.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return decodeCString(buffer)
    }

    static func canonicalIPv6(_ address: String) -> String? {
        guard !address.contains("%") else { return nil }
        var addr = in6_addr()
        guard address.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
            return nil
        }
        return decodeCString(buffer).lowercased()
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        let utf8 = buffer[..<end].map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }

    private static func validateCIDR(_ value: String) -> Result<BypassEntry, BypassEntryValidationError> {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .failure(.invalidFormat)
        }
        let address = String(parts[0])
        let prefixString = String(parts[1])
        guard !address.isEmpty,
            !prefixString.isEmpty,
            prefixString.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x30 && $0.value <= 0x39 }),
            let prefix = Int(prefixString)
        else {
            return .failure(.invalidFormat)
        }

        // Prefix length 0 (`0.0.0.0/0` or `::/0`) would bypass all traffic and is rejected.
        if let ipv4 = canonicalIPv4(address), (1...32).contains(prefix) {
            return .success(.ipOrCIDR("\(ipv4)/\(prefix)"))
        }
        if let ipv6 = canonicalIPv6(address), (1...128).contains(prefix) {
            return .success(.ipOrCIDR("\(ipv6)/\(prefix)"))
        }
        return .failure(.invalidFormat)
    }

    private static func normalizedDomain(_ value: String) -> String? {
        let lowered = value.lowercased()
        let host: String
        let hasWildcard: Bool
        if lowered.hasPrefix("*.") {
            host = String(lowered.dropFirst(2))
            hasWildcard = true
        } else {
            host = lowered
            hasWildcard = false
        }

        guard !host.isEmpty,
            host.count <= 253,
            !host.contains("*"),
            !host.hasPrefix("."),
            !host.hasSuffix("."),
            !host.contains("..")
        else {
            return nil
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return nil }
        for label in labels {
            guard isValidDomainLabel(label) else {
                return nil
            }
        }

        // Reject all-numeric TLDs (e.g. malformed IPv4 like "999.1.1.1" or "192.168.1").
        if let lastLabel = labels.last,
            lastLabel.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 })
        {
            return nil
        }

        return hasWildcard ? "*.\(host)" : host
    }

    private static func isValidDomainLabel(_ label: Substring) -> Bool {
        guard (1...63).contains(label.count),
            !label.hasPrefix("-"),
            !label.hasSuffix("-")
        else {
            return false
        }
        return label.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x61 && v <= 0x7A)  // a-z
                || (v >= 0x30 && v <= 0x39)  // 0-9
                || v == 0x2D  // -
                || v == 0x5F  // _ (internal/corporate hostnames; matches HelperValidator)
        }
    }
}

/// Persistent user configuration for networks that bypass Mew (System Proxy and TUN).
public struct BypassNetworkConfig: Codable, Sendable, Equatable {
    /// Upper bound on custom entries so combined presets + custom entries stay well within
    /// `HelperValidator.maxBypassDomainCount` (512).
    public static let maxCustomEntries = 256

    public var enabledPresets: Set<BypassPresetID>
    public var customEntries: [String]

    public static let `default` = BypassNetworkConfig(
        enabledPresets: BypassPresetID.defaultEnabled,
        customEntries: []
    )

    public init(
        enabledPresets: Set<BypassPresetID> = BypassPresetID.defaultEnabled,
        customEntries: [String] = []
    ) {
        self.enabledPresets = enabledPresets
        self.customEntries = Array(customEntries.prefix(Self.maxCustomEntries))
    }

    private enum CodingKeys: String, CodingKey {
        case enabledPresets
        case customEntries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let presets = try container.decode([BypassPresetID].self, forKey: .enabledPresets)
        let custom = try container.decode([String].self, forKey: .customEntries)
        self.enabledPresets = Set(presets)
        self.customEntries = Array(custom.prefix(Self.maxCustomEntries))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Emit presets in canonical `BypassPresetID.allCases` order for deterministic JSON.
        let orderedPresets = BypassPresetID.allCases.filter { enabledPresets.contains($0) }
        try container.encode(orderedPresets, forKey: .enabledPresets)
        try container.encode(Array(customEntries.prefix(Self.maxCustomEntries)), forKey: .customEntries)
    }

    /// Entries formatted for macOS `SCPreferences` `ExceptionsList` (`kSCPropNetProxiesExceptionsList`).
    ///
    /// Includes all CIDRs and domains from enabled presets followed by valid custom entries,
    /// deduplicated in deterministic order. macOS SystemConfiguration / `CFNetwork` accepts
    /// domain suffixes (`*.local`), hostnames, plain IPs, and CIDR prefixes (`192.168.0.0/16`,
    /// `10.0.0.0/8`, `169.254.0.0/16`). Host-length masks (`/32` for IPv4, `/128` for IPv6) are
    /// stripped to plain IP addresses for exact host matching.
    public var systemProxyBypassEntries: [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ candidate: String) {
            if seen.insert(candidate).inserted {
                result.append(candidate)
            }
        }

        for preset in BypassPresetID.allCases where enabledPresets.contains(preset) {
            for cidr in preset.cidrs {
                append(Self.systemProxyFormat(cidr))
            }
            for domain in preset.domains {
                append(domain)
            }
        }

        for raw in customEntries.prefix(Self.maxCustomEntries) {
            if case .success(let entry) = BypassEntryValidator.validate(raw) {
                switch entry {
                case .ipOrCIDR(let value):
                    append(Self.systemProxyFormat(value))
                case .domain(let value):
                    append(value)
                }
            }
        }

        return result
    }

    /// IP/CIDR entries formatted for mihomo TUN `route-exclude-address`.
    ///
    /// Includes only IP and CIDR entries from enabled presets and valid IP/CIDR custom entries,
    /// deduplicated in deterministic order. Domain entries are excluded because TUN route tables
    /// accept only IP/CIDR prefixes, and plain IPs are normalized to `/32` (IPv4) or `/128` (IPv6).
    public var tunRouteExcludeAddresses: [String] {
        var result: [String] = []
        var seen = Set<String>()

        func append(_ candidate: String) {
            if seen.insert(candidate).inserted {
                result.append(candidate)
            }
        }

        for preset in BypassPresetID.allCases where enabledPresets.contains(preset) {
            for cidr in preset.cidrs {
                append(Self.tunCIDRFormat(cidr))
            }
        }

        for raw in customEntries.prefix(Self.maxCustomEntries) {
            if case .success(.ipOrCIDR(let value)) = BypassEntryValidator.validate(raw) {
                append(Self.tunCIDRFormat(value))
            }
        }

        return result
    }

    /// Encodes the configuration as deterministic UTF-8 JSON for preference storage.
    public func encodeJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
            let json = String(data: data, encoding: .utf8)
        else {
            assertionFailure("BypassNetworkConfig JSON encoding failed")
            return nil
        }
        return json
    }

    /// Decodes stored JSON, falling back to `.default` when empty or corrupt.
    public static func decodeJSON(_ json: String) -> BypassNetworkConfig {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let data = trimmed.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(BypassNetworkConfig.self, from: data)
        else {
            return .default
        }
        return decoded
    }

    private static func systemProxyFormat(_ ipOrCIDR: String) -> String {
        if ipOrCIDR.hasSuffix("/32") {
            let address = String(ipOrCIDR.dropLast(3))
            if let canonical = BypassEntryValidator.canonicalIPv4(address) {
                return canonical
            }
        } else if ipOrCIDR.hasSuffix("/128") {
            let address = String(ipOrCIDR.dropLast(4))
            if let canonical = BypassEntryValidator.canonicalIPv6(address) {
                return canonical
            }
        }
        return ipOrCIDR
    }

    private static func tunCIDRFormat(_ ipOrCIDR: String) -> String {
        if ipOrCIDR.contains("/") {
            return ipOrCIDR
        }
        return BypassEntryValidator.canonicalIPv4(ipOrCIDR) != nil ? "\(ipOrCIDR)/32" : "\(ipOrCIDR)/128"
    }
}
