/// Placeholder proxies, groups and subscriptions shaped like a real provider's config,
/// shown until the mihomo domain replaces them. Not a test double: release builds show
/// it too, so it is not `#if DEBUG`. All names are synthetic.
enum PrototypeData {
    /// The main group. Not the subscription's name: "机场 A" is the subscription.
    static let mainGroupName = "节点选择"
    static let subscriptionName = "机场 A"
    static let availableUpdate = "1.2.0"
    static let mixedPort = 7890
    /// The latest sample when the panel first opens: ↑ 12 KB/s, ↓ 1.3 MB/s.
    static let currentTraffic = TrafficSample(upload: 12_000, download: 1_300_000)

    /// Types and UDP as mihomo reports them, in a realistic mix. A name never decides them:
    /// "Vless" in a name is the provider's word. 日本03 has not been tested yet.
    /// Delays cover every colour step: under 150 ms, 150-299, 300-599 (美国02) and 600 and up
    /// (圣何塞04), plus timeouts (香港05, 新加坡06) and an untested node (日本03).
    static let nodeList: [ProxyNode] = [
        node("🇭🇰【亚洲】香港01丨直连", "Shadowsocks", udp: true, 86),
        node("🇭🇰【亚洲】香港02丨直连", "Shadowsocks", udp: true, 112),
        node("🇭🇰【亚洲】香港03丨IEPL【1.5x】", "Trojan", udp: true, 48),
        node("🇭🇰【亚洲】香港04丨Vless", "Vless", udp: true, 131),
        node("🇭🇰【亚洲】香港01丨V6【1x】", "Vmess", udp: true, 96),
        node("🇭🇰【亚洲】香港05丨家宽【3x】", "Socks5", udp: false, nil),
        node("🇸🇬 【亚洲】新加坡01丨Vless", "Vless", udp: true, 140),
        node("🇸🇬 【亚洲】新加坡02丨Vless", "Vless", udp: false, 152),
        node("🇸🇬【亚洲】新加坡03丨直连", "Shadowsocks", udp: true, 118),
        node("🇸🇬【亚洲】新加坡04丨直连", "Hysteria2", udp: true, 165),
        node("🇸🇬【亚洲】新加坡05丨IEPL【1.5x】", "Trojan", udp: false, 74),
        node("🇸🇬【亚洲】新加坡06丨测试", "AnyTLS", udp: true, nil),
        node("🇸🇬【亚洲】新加坡07丨V6", "Vmess", udp: true, 188),
        node("🇸🇬【亚洲】新加坡08丨游戏专线【2x】低延迟 UDP 加速 超长的备注文字", "Tuic", udp: true, 69),
        node("🇯🇵【亚洲】日本01丨直连", "Shadowsocks", udp: true, 64),
        node("🇯🇵【亚洲】日本02丨直连", "Hysteria2", udp: true, 71),
        untested("🇯🇵【亚洲】日本03丨测试", "Hysteria", udp: true),
        node("🇯🇵【亚洲】日本04丨IEPL【1.5x】", "Trojan", udp: true, 52),
        node("🇯🇵【亚洲】日本05丨Vless", "Vless", udp: true, 97),
        node("🇯🇵【亚洲】东京06丨原生【2x】", "Shadowsocks", udp: true, 108),
        node("🇰🇷【亚洲】韩国01三网优化 2x", "Vmess", udp: false, 83),
        node("🇰🇷【亚洲】韩国02丨直连", "Shadowsocks", udp: true, 121),
        node("🇺🇸【北美洲】美国01原生丨直连【2x】", "Shadowsocks", udp: true, 212),
        node("🇺🇸【北美洲】美国02丨直连", "Trojan", udp: true, 342),
        node("🇺🇸【北美洲】洛杉矶03丨Vless", "Vless", udp: true, 268),
        node("🇺🇸【北美洲】圣何塞04丨IEPL【3x】限时特价 CN2 GIA 专线 Premium", "Trojan", udp: false, 720),
    ]

    /// The large provider's extra nodes (`.manyGroups`): more regions, same naming style.
    static let extraNodeList: [ProxyNode] = [
        node("🇹🇼【亚洲】台湾01丨直连", "Shadowsocks", udp: true, 58),
        node("🇹🇼【亚洲】台湾02丨IEPL【1.5x】", "Trojan", udp: true, 44),
        node("🇹🇼【亚洲】台北03丨家宽【3x】", "Socks5", udp: false, 77),
        node("🇯🇵【亚洲】大阪07丨直连", "Hysteria2", udp: true, 69),
        node("🇯🇵【亚洲】日本08丨V6", "Vmess", udp: true, nil),
        node("🇸🇬【亚洲】新加坡09丨直连", "Shadowsocks", udp: true, 124),
        node("🇺🇸【北美洲】西雅图05丨直连", "Tuic", udp: true, 233),
        node("🇺🇸【北美洲】达拉斯06丨Vless【0.5x】", "Vless", udp: true, 251),
        node("🇨🇦【北美洲】加拿大01丨直连", "Shadowsocks", udp: true, 241),
        node("🇬🇧【欧洲】英国01丨直连", "Shadowsocks", udp: true, 286),
        node("🇬🇧【欧洲】伦敦02丨IEPL【2x】", "Trojan", udp: true, 199),
        node("🇩🇪【欧洲】德国01丨直连", "Shadowsocks", udp: false, 302),
        node("🇫🇷【欧洲】法国01丨Vless", "Vless", udp: true, nil),
        node("🇳🇱【欧洲】荷兰01丨直连", "Hysteria2", udp: true, 278),
    ]

    /// Every node any scenario lists, for delay lookups.
    static let nodes: [String: ProxyNode] = {
        var all = nodeList + extraNodeList
        #if DEBUG
            all += StressData.nodes
        #endif
        return Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    }()

    /// The provider's account facts, listed as fake nodes in every group.
    static let infoEntries = [
        "剩余流量：58.14 GB",
        "距离下次重置剩余：10 天",
        "套餐到期：2027-01-12",
        "建议：感到卡顿请切换到专线节点",
        "官网：https://example.com",
        "备用官网：https://example.org",
    ]

    /// Every node the scenario's subscription lists, in its order.
    static func nodeNames(for scenario: PrototypeScenario) -> [String] {
        #if DEBUG
            if scenario == .stress { return StressData.nodes.map(\.name) }
        #endif
        return (scenario == .manyGroups ? nodeList + extraNodeList : nodeList).map(\.name)
    }

    static func groups(for scenario: PrototypeScenario) -> [ProxyGroup] {
        #if DEBUG
            if scenario == .stress { return StressData.groups }
        #endif
        return scenario == .manyGroups ? manyGroups : groups
    }

    static var groups: [ProxyGroup] {
        let nodeNames = nodeList.map(\.name)
        func group(_ name: String, lead: [String], selected: String? = nil) -> ProxyGroup {
            ProxyGroup(name: name, members: lead + infoEntries + nodeNames, selected: selected ?? lead[0])
        }
        return [
            group(mainGroupName, lead: [], selected: "🇭🇰【亚洲】香港01丨直连"),
            group("🤖 AI 服务", lead: [mainGroupName], selected: "🇺🇸【北美洲】美国01原生丨直连【2x】"),
            group("📺 流媒体", lead: [mainGroupName, "DIRECT"]),
            group("📲 Telegram", lead: [mainGroupName, "DIRECT"]),
            group("📱 社交媒体", lead: [mainGroupName]),
            group("🌐 Google 服务", lead: [mainGroupName]),
            group("🎮 游戏平台", lead: [mainGroupName, "DIRECT"], selected: "DIRECT"),
            group("🍎 Apple 服务", lead: ["DIRECT", mainGroupName]),
            group("🪟 Microsoft 服务", lead: [mainGroupName, "DIRECT"]),
            group("🛑 广告拦截", lead: ["REJECT", "DIRECT"]),
        ] + automaticGroups
    }

    /// One group of each automatic kind, last in the list: url-test over every node,
    /// a url-test over Japan's with one pinned by hand, fallback over Japan's,
    /// load-balance over Hong Kong's and Singapore's, and a relay from Hong Kong on to the
    /// US. They list nodes only, as providers keep info entries out of tested groups.
    private static var automaticGroups: [ProxyGroup] {
        let nodeNames = nodeList.map(\.name)
        let japan = nodeNames.filter { $0.hasPrefix("🇯🇵") }
        let balanced = nodeNames.filter { $0.hasPrefix("🇭🇰") || $0.hasPrefix("🇸🇬") }
        return [
            ProxyGroup(name: "♻️ 自动选择", kind: .urlTest, members: nodeNames, selected: fastest(of: nodeNames)),
            ProxyGroup(
                name: pinnedGroupName, kind: .urlTest, members: japan, selected: pinnedNodeName,
                pinned: pinnedNodeName),
            ProxyGroup(name: "🔯 故障转移", kind: .fallback, members: japan, selected: firstAlive(of: japan)),
            ProxyGroup(name: "⚖️ 负载均衡", kind: .loadBalance, members: balanced, selected: nil),
            ProxyGroup(
                name: relayGroupName, kind: .relay,
                members: ["🇭🇰【亚洲】香港03丨IEPL【1.5x】", "🇺🇸【北美洲】美国01原生丨直连【2x】"], selected: nil),
        ]
    }

    /// The url-test group a person pinned a node in, and that node: not its fastest.
    static let pinnedGroupName = "🇯🇵 日本自动"
    static let pinnedNodeName = "🇯🇵【亚洲】日本02丨直连"
    static let relayGroupName = "🔗 中转链路"

    /// The node with the lowest delay: what a url-test group routes through until a person
    /// pins another.
    static func fastest(of names: [String]) -> String? {
        let timed = names.compactMap { name -> (name: String, milliseconds: Int)? in
            guard case .milliseconds(let value)? = nodes[name]?.latency else { return nil }
            return (name, value)
        }
        return timed.min { $0.milliseconds < $1.milliseconds }?.name
    }

    /// The first node that did not time out: what a fallback group routes through until a
    /// person pins another.
    static func firstAlive(of names: [String]) -> String? {
        names.first { name in
            if case .milliseconds? = nodes[name]?.latency { true } else { false }
        }
    }

    static let manyGroupsMainName = "🚀 节点选择"

    /// 22 groups shaped like a large provider's: the main group, an automatic group and
    /// four region groups it picks from, then 16 service groups that follow it. Three
    /// service groups were changed by hand.
    static var manyGroups: [ProxyGroup] {
        let all = nodeList + extraNodeList
        let nodeNames = all.map(\.name)
        let regions: [(name: String, flag: String)] = [
            ("🇭🇰 香港节点", "🇭🇰"), ("🇯🇵 日本节点", "🇯🇵"), ("🇸🇬 狮城节点", "🇸🇬"), ("🇺🇸 美国节点", "🇺🇸"),
        ]
        let regionGroups = regions.map { region in
            let members = nodeNames.filter { $0.hasPrefix(region.flag) }
            return ProxyGroup(name: region.name, members: members, selected: members[0])
        }
        let auto = "♻️ 自动选择"
        let main = ProxyGroup(
            name: manyGroupsMainName,
            members: [auto] + regions.map(\.name) + infoEntries + nodeNames,
            selected: "🇭🇰【亚洲】香港03丨IEPL【1.5x】"
        )
        func service(_ name: String, lead: [String] = [manyGroupsMainName, "DIRECT"], selected: String? = nil)
            -> ProxyGroup
        {
            ProxyGroup(name: name, members: lead + nodeNames, selected: selected ?? lead[0])
        }
        let services = [
            service(
                "🤖 OpenAI",
                lead: [manyGroupsMainName, "🇺🇸 美国节点", "🇯🇵 日本节点"],
                selected: "🇺🇸 美国节点"
            ),
            service("🧠 Claude", selected: "🇺🇸【北美洲】美国01原生丨直连【2x】"),
            service("✨ Gemini"),
            service("📺 YouTube"),
            service("🎬 Netflix"),
            service("🎞 Disney+"),
            service("🎵 Spotify"),
            service("📲 Telegram"),
            service("🐦 X"),
            service("📘 Meta"),
            service("🌐 Google"),
            service("🍎 Apple", lead: ["DIRECT", manyGroupsMainName]),
            service("🪟 Microsoft"),
            service("🎮 Steam", selected: "DIRECT"),
            service("🛑 广告拦截", lead: ["REJECT", "DIRECT"]),
            service("🐟 漏网之鱼"),
        ]
        let autoGroup = ProxyGroup(name: auto, kind: .urlTest, members: nodeNames, selected: fastest(of: nodeNames))
        return [main, autoGroup] + regionGroups + services
    }

    /// One of each state the subscription row and its flyout show: healthy and current,
    /// failed, updating, about to expire, nearly used up. The large provider adds two.
    static func subscriptions(for scenario: PrototypeScenario) -> [Subscription] {
        let hour: Duration = .seconds(3600)
        let day: Duration = .seconds(86_400)
        #if DEBUG
            if scenario == .stress { return StressData.subscriptions }
        #endif
        func usage(_ used: Double, of total: Double, expiresIn: Duration, on date: String) -> Subscription.Usage {
            Subscription.Usage(usedGigabytes: used, totalGigabytes: total, expiresAt: expiresIn, expiryDate: date)
        }
        let standard = [
            Subscription(
                name: subscriptionName, updatedAt: hour * -2, failure: nil,
                usage: usage(1.86, of: 60, expiresIn: day * 28, on: "12-31")),
            Subscription(
                name: "机场 B", updatedAt: day * -2, failure: .init(reason: .timedOut, at: hour * -3),
                usage: usage(20.4, of: 100, expiresIn: day * 60, on: "02-01")),
            Subscription(
                name: updatingSubscriptionName, updatedAt: hour * -26, failure: nil,
                usage: usage(88.2, of: 200, expiresIn: day * 88, on: "03-01")),
            Subscription(
                name: "备用 · 低倍率", updatedAt: hour * -5, failure: nil,
                usage: usage(12, of: 50, expiresIn: day * 3, on: "12-06")),
            Subscription(
                name: "超长名字的备用订阅服务 Premium", updatedAt: .seconds(-40 * 60), failure: nil,
                usage: usage(940, of: 1000, expiresIn: day * 209, on: "06-30")),
        ]
        guard scenario == .manyGroups else { return standard }
        return standard + [
            Subscription(
                name: "朋友分享", updatedAt: day * -9, failure: .init(reason: .httpStatus(403), at: day * -1),
                usage: nil),
            Subscription(
                name: "公司专线", updatedAt: hour * -7, failure: nil,
                usage: usage(310, of: 1000, expiresIn: day * 150, on: "05-02")),
        ]
    }

    /// The subscription that is already updating when the panel first opens.
    static let updatingSubscriptionName = "Nebula Cloud"
    /// How long the prototype pretends an update takes.
    static let updateDuration: Duration = .seconds(2)

    // MARK: Core resources

    /// What the running config gives the 内核 submenu's maintenance rows to act on, with
    /// times on the model's clock (negative: before the panel's first sample).
    struct CoreResources: Equatable {
        var geoUpdatedAt: Duration
        /// When the config's rule providers fetched from a link were last updated (the
        /// oldest of them); nil when it has none, so 更新规则集合 does not show.
        var ruleProvidersUpdatedAt: Duration?
        /// The same for proxy providers and 更新代理集合.
        var proxyProvidersUpdatedAt: Duration?
        /// Whether DNS runs in fake-ip mode, which 清除 Fake-IP 缓存 needs.
        var usesFakeIP: Bool
    }

    /// Every row shows by default; 很多组 stands for a config written out in full, with no
    /// providers and no fake-ip, so its submenu shows the rows it hides.
    static func coreResources(for scenario: PrototypeScenario) -> CoreResources {
        let hour: Duration = .seconds(3600)
        guard scenario != .manyGroups else {
            return CoreResources(
                geoUpdatedAt: hour * -72, ruleProvidersUpdatedAt: nil, proxyProvidersUpdatedAt: nil, usesFakeIP: false)
        }
        return CoreResources(
            geoUpdatedAt: hour * -72, ruleProvidersUpdatedAt: hour * -2, proxyProvidersUpdatedAt: hour * -20,
            usesFakeIP: true)
    }

    // MARK: Delay tests

    /// The delay of every node that has been tested, as the panel opens.
    static let initialLatencies: [String: Latency] = nodes.compactMapValues(\.latency)
    /// 全局 is mihomo's `GLOBAL`, a selector over every proxy.
    static let globalName = "GLOBAL"
    /// How long a node that does not answer takes to give up.
    static let testTimeout: Duration = .seconds(2)

    /// How long the prototype pretends testing a node takes: a few hundred milliseconds,
    /// staggered by the node's place in the run so results arrive one by one; a node that
    /// times out takes the whole limit.
    static func testDuration(placeInRun index: Int, outcome: Latency) -> Duration {
        outcome == .timeout ? testTimeout : .milliseconds(300 + (index * 97) % 700)
    }

    /// What testing `name` finds the `round`-th time: its delay moved a little, so a re-test
    /// shows; a node that times out times out again; one never tested answers.
    static func testOutcome(of name: String, round: Int) -> Latency {
        let seed = name.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1009 }
        switch nodes[name]?.latency {
        case .timeout?: return .timeout
        case .milliseconds(let base)?: return .milliseconds(max(12, base + (seed + round * 17) % 41 - 20))
        case nil: return .milliseconds(60 + seed % 120)
        }
    }

    // MARK: Traffic

    /// What a person's apps send in 规则, by the group a rule sends it to, its share of the
    /// bytes and how many connections carry it. Through the groups' current picks this
    /// comes out at about 68% 香港 01, 22% 美国 01 and 10% 直连; the ad block's
    /// connections move nothing anyone sees, and are left out.
    static func ruleFlows(for scenario: PrototypeScenario) -> [(group: String, weight: Double, connections: Int)] {
        #if DEBUG
            if scenario == .stress {
                return [("📺 YouTube", 0.5, 12), ("🧠 Claude", 0.3, 8), ("🍎 Apple", 0.2, 6), ("🛑 广告拦截", 0, 2)]
            }
        #endif
        if scenario == .manyGroups {
            return [
                ("📺 YouTube", 0.40, 8), ("🌐 Google", 0.28, 10), ("🧠 Claude", 0.22, 6), ("🍎 Apple", 0.10, 6),
                ("🛑 广告拦截", 0, 2),
            ]
        }
        return [
            ("📺 流媒体", 0.40, 8), ("📱 社交媒体", 0.28, 10), ("🤖 AI 服务", 0.22, 6), ("🍎 Apple 服务", 0.10, 6),
            ("🛑 广告拦截", 0, 2),
        ]
    }

    /// Connections in 全局 and 直连, where one target takes everything.
    static let singleTargetConnections = 30
    /// Connections kept open while nothing moves (`.idle`).
    static let idleConnections = 6

    // MARK: Exit measurements

    /// Simulated /cdn-cgi/trace probes, three per exit, at least one node in each state
    /// the hero shows. A node missing here has not been probed yet.
    static let probes: [String: [ProbeAttempt]] = [
        // Measured, everything agrees.
        "🇭🇰【亚洲】香港01丨直连": Array(repeating: .trace(TraceResult(ip: "203.0.113.18", loc: "HK", colo: "HKG")), count: 3),
        "🇭🇰【亚洲】香港03丨IEPL【1.5x】": Array(
            repeating: .trace(TraceResult(ip: "203.0.113.31", loc: "HK", colo: "HKG")), count: 3),
        // A US IP that reaches Cloudflare in Singapore.
        "🇺🇸【北美洲】美国01原生丨直连【2x】": Array(
            repeating: .trace(TraceResult(ip: "198.51.100.7", loc: "US", colo: "SIN")), count: 3),
        // Named Korea, measured in Japan.
        "🇰🇷【亚洲】韩国02丨直连": Array(
            repeating: .trace(TraceResult(ip: "192.0.2.44", loc: "JP", colo: "NRT")), count: 3),
        // Balanced over two servers: the probes disagree.
        "🇸🇬【亚洲】新加坡03丨直连": [
            .trace(TraceResult(ip: "203.0.113.90", loc: "SG", colo: "SIN")),
            .trace(TraceResult(ip: "203.0.113.91", loc: "SG", colo: "SIN")),
            .trace(TraceResult(ip: "203.0.113.120", loc: "SG", colo: "HKG")),
        ],
        // Every probe failed: the name is the only hint.
        "🇯🇵【亚洲】日本01丨直连": [.failed, .failed, .failed],
    ]

    /// Simulated probes that bypass the core: this Mac's own public exit, where websites
    /// see DIRECT traffic.
    static let directProbes: [ProbeAttempt] = Array(
        repeating: .trace(TraceResult(ip: "192.0.2.25", loc: "CN", colo: "SHA")), count: 3)

    /// `export` lines for a terminal, pointing at the core's mixed port. `no_proxy` lists only
    /// entries every client reads the same way; CIDR ranges and wildcards differ between tools.
    static let terminalProxyCommand =
        "export https_proxy=http://127.0.0.1:\(mixedPort) http_proxy=http://127.0.0.1:\(mixedPort) "
        + "all_proxy=socks5://127.0.0.1:\(mixedPort) no_proxy=localhost,127.0.0.1,::1,.local"

    /// A tested node: `nil` milliseconds is a timeout.
    private static func node(_ name: String, _ type: String, udp: Bool, _ milliseconds: Int?) -> ProxyNode {
        ProxyNode(
            name: name, type: type, supportsUDP: udp, latency: milliseconds.map(Latency.milliseconds) ?? .timeout)
    }

    private static func untested(_ name: String, _ type: String, udp: Bool) -> ProxyNode {
        ProxyNode(name: name, type: type, supportsUDP: udp, latency: nil)
    }
}
