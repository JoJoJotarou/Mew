/// Value types the panel shows. Shaped like mihomo's API (groups of named proxies, each
/// group pointing at one member) so the mihomo domain can replace `PrototypeData` later.

/// How the core routes traffic: through rules, everything through the proxy, or nothing.
enum OutboundMode: String, CaseIterable, Sendable {
    case rule
    case global
    case direct
}

/// A delay test's result.
enum Latency: Hashable, Sendable {
    case milliseconds(Int)
    case timeout

    /// How a delay reads, after the grading mihomo clients share: fast in green, slow in
    /// orange, failed in red. They split fast from slow between 250 ms (Clash Verge Rev)
    /// and 600 ms (FlClash); Mew takes ClashX Meta's 300.
    enum Tone {
        case fast
        case slow
        case failed
    }

    var tone: Tone {
        switch self {
        case .milliseconds(let value) where value < 300: .fast
        case .milliseconds: .slow
        case .timeout: .failed
        }
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        switch (lhs, rhs) {
        case (.milliseconds(let a), .milliseconds(let b)): .milliseconds(a + b)
        default: .timeout
        }
    }
}

/// One server from the subscription, as mihomo describes it.
struct ProxyNode: Hashable, Sendable {
    let name: String
    /// mihomo's `type` string, verbatim: "Vless", "Shadowsocks", "Hysteria2".
    let type: String
    /// mihomo's `udp`: whether the node relays UDP.
    let supportsUDP: Bool
    /// nil until the node has been tested.
    let latency: Latency?
}

/// How a group picks its member (mihomo's group `type`).
enum GroupKind: String, Hashable, Sendable {
    case select
    case urlTest
    case fallback
    case loadBalance
    case relay

    /// Whether a person can fix a member: `PUT /proxies/{group}` takes `Selector`,
    /// `URLTest` and `Fallback` (`SelectAble`), and refuses `LoadBalance` and `Relay`.
    var acceptsPick: Bool {
        switch self {
        case .select, .urlTest, .fallback: true
        case .loadBalance, .relay: false
        }
    }

    /// Whether a person's pick is a pin over the group's own choice, undone by picking the
    /// same member again, rather than the choice itself.
    var pins: Bool {
        self == .urlTest || self == .fallback
    }

    /// mihomo's `type` string, verbatim, as Clash Verge Rev's own group list shows it. Its
    /// translated strategy sentences ("Select proxy based on URL test delay") are far too
    /// long for a flyout's one-line footer.
    var mihomoType: String {
        switch self {
        case .select: "Selector"
        case .urlTest: "URLTest"
        case .fallback: "Fallback"
        case .loadBalance: "LoadBalance"
        case .relay: "Relay"
        }
    }
}

/// A proxy group and the member it currently routes through. Members are names of nodes,
/// other groups, the built-ins `DIRECT` and `REJECT`, or a provider's info entries.
struct ProxyGroup: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    var kind: GroupKind = .select
    let members: [String]
    /// The member the group routes through (mihomo's `now`). nil for load-balance, which
    /// spreads traffic over its members instead of using one.
    var selected: String?
    /// The member a person fixed in a url-test or fallback group (mihomo's `fixed`).
    var pinned: String?
}

/// A relay: traffic dials through `via` first, then exits at `exitName`.
struct ProxyChain: Hashable, Sendable {
    let name: String
    let via: String
    let exitName: String
    /// The exit leg's own delay; the chain's latency adds the first hop's.
    let exitLegLatency: Latency
}

/// A remote subscription: where the groups and nodes come from. Times are on the model's
/// timeline (`MenuBarModel.now`, from the injected clock): negative is before the panel's
/// model started.
struct Subscription: Identifiable, Hashable, Sendable {
    struct Usage: Hashable, Sendable {
        let usedGigabytes: Double
        let totalGigabytes: Double
        /// When the plan ends, on the model's timeline.
        let expiresAt: Duration
        /// The same moment as the provider writes it, "12-31". The prototype has no wall
        /// clock to format `expiresAt` with.
        let expiryDate: String

        /// What is left of the traffic, 0...1.
        var fractionLeft: Double { max(0, 1 - usedGigabytes / totalGigabytes) }
    }

    /// Why the last update failed, and when.
    struct Failure: Hashable, Sendable {
        enum Reason: Hashable, Sendable {
            case timedOut
            case httpStatus(Int)
        }

        let reason: Reason
        let at: Duration
    }

    var id: String { name }
    let name: String
    /// The last update that succeeded.
    var updatedAt: Duration
    /// Set while the last attempt failed; the config from `updatedAt` stays in use.
    var failure: Failure?
    /// nil when the provider sends no usage header.
    let usage: Usage?
}

/// What the subscription row shows instead of the usage, most urgent first.
enum SubscriptionBadge: Equatable {
    case updating
    case failed
    case expired
    case expiresSoon(days: Int)
    case lowTraffic(percentLeft: Int)

    /// A plan this close to its end, or with this little traffic left, earns a badge.
    static let expiryWarning: Duration = .seconds(7 * 86_400)
    static let lowTrafficFraction = 0.10

    static func resolve(_ subscription: Subscription, isUpdating: Bool, now: Duration) -> Self? {
        if isUpdating { return .updating }
        if subscription.failure != nil { return .failed }
        guard let usage = subscription.usage else { return nil }
        let left = usage.expiresAt - now
        if left <= .zero { return .expired }
        if left <= expiryWarning {
            let days = Int((Double(left.components.seconds) / 86_400).rounded(.up))
            return .expiresSoon(days: days)
        }
        if usage.fractionLeft <= lowTrafficFraction {
            return .lowTraffic(percentLeft: Int((usage.fractionLeft * 100).rounded()))
        }
        return nil
    }
}

/// How urgent a subscription's plan end or traffic is: the colour of its expiry date and
/// of its usage ring in the subscription flyout. The thresholds are the badge's.
enum SubscriptionAlert: Equatable {
    /// Ends within `SubscriptionBadge.expiryWarning`, or `lowTrafficFraction` or less left.
    case warning
    /// Ended, or no traffic left.
    case critical
}

extension Subscription.Usage {
    func expiryAlert(now: Duration) -> SubscriptionAlert? {
        let left = expiresAt - now
        if left <= .zero { return .critical }
        return left <= SubscriptionBadge.expiryWarning ? .warning : nil
    }

    var trafficAlert: SubscriptionAlert? {
        if fractionLeft <= 0 { return .critical }
        return fractionLeft <= SubscriptionBadge.lowTrafficFraction ? .warning : nil
    }

    /// The share of the traffic used, 0...1.
    var fractionUsed: Double { 1 - fractionLeft }
}
