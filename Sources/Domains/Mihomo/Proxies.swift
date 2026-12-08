/// mihomo's answer to `GET /proxies`: every proxy and policy group it knows, by name.
/// Decoding fails on a malformed payload instead of returning an empty snapshot, so a
/// broken core shows up as an error rather than as "no proxies".
public struct ProxySnapshot: Equatable, Sendable, Decodable {
    /// Keyed by the name mihomo uses for the proxy or group.
    public let proxies: [String: ProxyNode]

    public init(proxies: [String: ProxyNode]) {
        self.proxies = proxies
    }
}

public struct ProxyNode: Equatable, Sendable, Decodable {
    public let name: String
    /// mihomo's type string, such as `Shadowsocks`, `Direct` or `Selector`.
    public let type: String
    /// Recent delay tests, oldest first.
    public let history: [DelayPoint]
    /// Groups except `LoadBalance`: the member in use.
    public let now: String?
    /// Groups only: every member, in configuration order, then the members its providers bring.
    public let all: [String]?
    /// `URLTest` and `Fallback` only: the member a person pinned, nil when none.
    public let fixed: String?
    /// Whether the proxy relays UDP.
    public let udp: Bool

    public init(
        name: String, type: String, history: [DelayPoint], now: String?, all: [String]?, fixed: String?,
        udp: Bool = false
    ) {
        self.name = name
        self.type = type
        self.history = history
        self.now = now
        self.all = all
        self.fixed = fixed
        self.udp = udp
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        type = try container.decode(String.self, forKey: .type)
        history = try container.decode([DelayPoint].self, forKey: .history)
        now = try container.decodeIfPresent(String.self, forKey: .now)
        all = try container.decodeIfPresent([String].self, forKey: .all)
        // mihomo sends "" for a group with nothing pinned.
        fixed = try container.decodeIfPresent(String.self, forKey: .fixed).flatMap { $0.isEmpty ? nil : $0 }
        udp = try container.decodeIfPresent(Bool.self, forKey: .udp) ?? false
    }

    /// Group types in mihomo v1.19, which dropped `relay` for `dialer-proxy`. Every other
    /// type is a single proxy.
    public var isGroup: Bool {
        ["Selector", "URLTest", "Fallback", "LoadBalance"].contains(type)
    }

    private enum CodingKeys: String, CodingKey {
        case name, type, history, now, all, fixed, udp
    }
}

public struct DelayPoint: Equatable, Sendable, Decodable {
    /// When mihomo ran the test, as the string it sent (RFC 3339 in the core's time zone).
    public let time: String
    /// Milliseconds; 0 when the test failed.
    public let delay: Int

    public init(time: String, delay: Int) {
        self.time = time
        self.delay = delay
    }
}
