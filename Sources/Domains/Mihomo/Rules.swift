/// mihomo's answer to `GET /rules`.
public struct RuleList: Equatable, Sendable, Decodable {
    public let rules: [Rule]

    public init(rules: [Rule]) {
        self.rules = rules
    }
}

public struct Rule: Equatable, Sendable, Decodable {
    /// mihomo's rule type string, such as `IPCIDR` or `Match`.
    public let type: String
    /// The rule's pattern; empty for `Match`.
    public let payload: String
    /// The proxy or group the rule sends matches to.
    public let proxy: String
    /// The rule's position in the configuration; the core only sends it in `GET /rules`.
    public let index: Int?
    /// Hit statistics for this rule.
    public let extra: Extra

    public init(type: String, payload: String, proxy: String, index: Int?, extra: Extra) {
        self.type = type
        self.payload = payload
        self.proxy = proxy
        self.index = index
        self.extra = extra
    }

    /// The `extra` block mihomo sends with every rule.
    public struct Extra: Equatable, Sendable, Decodable {
        public let disabled: Bool
        public let hitCount: Int
        /// When the rule last matched, as the string mihomo sent; the zero time when it never did.
        public let hitAt: String
        public let missCount: Int

        public init(disabled: Bool, hitCount: Int, hitAt: String, missCount: Int) {
            self.disabled = disabled
            self.hitCount = hitCount
            self.hitAt = hitAt
            self.missCount = missCount
        }
    }
}
