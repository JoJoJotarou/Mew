/// mihomo's answer to `GET /providers/proxies`.
public struct ProxyProviderList: Equatable, Sendable, Decodable {
    /// Keyed by the provider's name.
    public let providers: [String: ProxyProvider]

    public init(providers: [String: ProxyProvider]) {
        self.providers = providers
    }
}

public struct ProxyProvider: Equatable, Sendable, Decodable {
    public let name: String
    /// `Proxy` for a proxy provider.
    public let type: String
    /// `File`, `HTTP`, `Compatible` or `Inline`, naming how the provider was configured.
    public let vehicleType: String
    public let proxies: [ProxyNode]
    /// When the provider last loaded its nodes, as the string mihomo sent; the zero time
    /// (`0001-01-01T00:00:00Z`) for a provider that never fetched anything.
    public let updatedAt: String

    public init(
        name: String, type: String, vehicleType: String, proxies: [ProxyNode], updatedAt: String
    ) {
        self.name = name
        self.type = type
        self.vehicleType = vehicleType
        self.proxies = proxies
        self.updatedAt = updatedAt
    }
}

/// mihomo's answer to `GET /providers/rules`.
public struct RuleProviderList: Equatable, Sendable, Decodable {
    /// Keyed by the provider's name.
    public let providers: [String: RuleProvider]

    public init(providers: [String: RuleProvider]) {
        self.providers = providers
    }
}

public struct RuleProvider: Equatable, Sendable, Decodable {
    public let name: String
    /// `Rule` for a rule provider.
    public let type: String
    /// `File`, `HTTP`, `Compatible` or `Inline`, naming how the provider was configured.
    public let vehicleType: String
    /// `Domain`, `IPCIDR` or `Classical`.
    public let behavior: String
    public let ruleCount: Int
    /// When the provider last loaded its rules, as the string mihomo sent; the zero time
    /// (`0001-01-01T00:00:00Z`) for a provider that never fetched anything.
    public let updatedAt: String

    public init(
        name: String, type: String, vehicleType: String, behavior: String, ruleCount: Int,
        updatedAt: String
    ) {
        self.name = name
        self.type = type
        self.vehicleType = vehicleType
        self.behavior = behavior
        self.ruleCount = ruleCount
        self.updatedAt = updatedAt
    }
}
