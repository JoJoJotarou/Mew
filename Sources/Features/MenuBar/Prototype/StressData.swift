#if DEBUG
    /// A provider far larger than any real one (`.stress`, ⌃7), for measuring the panel's
    /// lists: 2000 nodes, a main group of 1000, 40 groups, 30 subscriptions. Built from a
    /// fixed seed, so every run lists the same names, types and delays. All names are
    /// synthetic.
    enum StressData {
        static let nodeCount = 2000
        static let mainGroupMemberCount = 1000
        static let groupCount = 40
        static let subscriptionCount = 30
        static let mainGroupName = "🚀 节点选择"

        private static let regions: [(flag: String, continent: String, places: [String])] = [
            ("🇭🇰", "亚洲", ["香港", "九龙", "新界"]),
            ("🇹🇼", "亚洲", ["台湾", "台北", "台中", "高雄"]),
            ("🇯🇵", "亚洲", ["日本", "东京", "大阪", "名古屋", "福冈"]),
            ("🇸🇬", "亚洲", ["新加坡", "狮城"]),
            ("🇰🇷", "亚洲", ["韩国", "首尔", "春川"]),
            ("🇮🇳", "亚洲", ["印度", "孟买"]),
            ("🇺🇸", "北美洲", ["美国", "洛杉矶", "圣何塞", "西雅图", "达拉斯", "纽约", "芝加哥"]),
            ("🇨🇦", "北美洲", ["加拿大", "多伦多", "温哥华"]),
            ("🇬🇧", "欧洲", ["英国", "伦敦", "曼彻斯特"]),
            ("🇩🇪", "欧洲", ["德国", "法兰克福", "柏林"]),
            ("🇫🇷", "欧洲", ["法国", "巴黎"]),
            ("🇳🇱", "欧洲", ["荷兰", "阿姆斯特丹"]),
            ("🇦🇺", "大洋洲", ["澳大利亚", "悉尼", "墨尔本"]),
            ("🇧🇷", "南美洲", ["巴西", "圣保罗"]),
            ("🇿🇦", "非洲", ["南非", "约翰内斯堡"]),
        ]
        private static let lines = ["直连", "IEPL", "IPLC", "家宽", "原生", "V6", "Vless", "中转", "专线", "BGP"]
        private static let rates = ["", "", "【0.5x】", "【1x】", "【1.5x】", "【2x】", "【3x】", " x1.5", " 2x"]
        private static let remarks = [
            "", "", "", "", " 低延迟 UDP 加速", " 解锁 Netflix Disney+ ChatGPT", " 限时特价 CN2 GIA 专线 Premium",
            " 超长的备注文字用来测试截断效果",
        ]
        /// mihomo's `type` strings in a realistic mix: Shadowsocks and Vless most common.
        private static let types = [
            "Shadowsocks", "Shadowsocks", "Shadowsocks", "Vless", "Vless", "Trojan", "Trojan", "Hysteria2", "Tuic",
            "AnyTLS", "Vmess",
        ]

        /// Every node, in the subscription's order.
        static let nodes: [ProxyNode] = {
            var random = SeededRandom(seed: 0x6D65_7721)
            var perPlace: [String: Int] = [:]
            return (0..<nodeCount).map { index in
                let region = regions[index % regions.count]
                let place = region.places[random.next(below: region.places.count)]
                let number = perPlace[place, default: 0] + 1
                perPlace[place] = number
                // Three digits keep every name apart from the other scenarios' nodes.
                let digits = String(number)
                let name =
                    "\(region.flag)【\(region.continent)】\(place)\(String(repeating: "0", count: 3 - digits.count))\(digits)丨"
                    + lines[random.next(below: lines.count)] + rates[random.next(below: rates.count)]
                    + remarks[random.next(below: remarks.count)]
                let latency: Latency? =
                    switch random.next(below: 20) {
                    case 0: nil
                    case 1, 2: .timeout
                    default: .milliseconds(30 + random.next(below: 450))
                    }
                return ProxyNode(
                    name: name, type: types[random.next(below: types.count)],
                    supportsUDP: random.next(below: 5) != 0, latency: latency)
            }
        }()

        /// The main group (1000 nodes and the provider's info entries), an automatic group
        /// over every node, a group per region, and service groups that follow the main one
        /// up to `groupCount`.
        static let groups: [ProxyGroup] = {
            let names = nodes.map(\.name)
            let auto = "♻️ 自动选择"
            let regionGroups = regions.map { region in
                let members = names.filter { $0.hasPrefix(region.flag) }
                return ProxyGroup(name: "\(region.flag) \(region.places[0])节点", members: members, selected: members[0])
            }
            let main = ProxyGroup(
                name: mainGroupName,
                members: PrototypeData.infoEntries + names.prefix(mainGroupMemberCount),
                selected: names[mainGroupMemberCount / 2]
            )
            let autoGroup = ProxyGroup(
                name: auto, kind: .urlTest, members: names, selected: PrototypeData.fastest(of: names))
            let fixed = [main, autoGroup] + regionGroups
            let serviceNames = [
                "🤖 OpenAI", "🧠 Claude", "✨ Gemini", "📺 YouTube", "🎬 Netflix", "🎞 Disney+", "🎵 Spotify",
                "📲 Telegram", "🐦 X", "📘 Meta", "🌐 Google", "🍎 Apple", "🪟 Microsoft", "🎮 Steam", "🎧 TikTok",
                "📹 Bilibili", "💬 Discord", "🛒 Amazon", "💳 PayPal", "🐙 GitHub", "📰 国外媒体", "🛑 广告拦截",
                "🐟 漏网之鱼",
            ]
            let lead = [mainGroupName, auto] + regionGroups.map(\.name) + ["DIRECT"]
            let services = serviceNames.prefix(groupCount - fixed.count).map { name in
                ProxyGroup(name: name, members: lead, selected: mainGroupName)
            }
            return fixed + services
        }()

        /// Every state the subscription row shows, over and over.
        static let subscriptions: [Subscription] = {
            let hour: Duration = .seconds(3600)
            let day: Duration = .seconds(86_400)
            let providers = ["机场", "云", "Cloud", "专线", "备用 · 低倍率", "朋友分享", "超长名字的备用订阅服务 Premium"]
            return (0..<subscriptionCount).map { index in
                let name = "\(providers[index % providers.count]) \(index + 1)"
                let used = Double((index * 37) % 100)
                let usage =
                    index % 9 == 8
                    ? nil
                    : Subscription.Usage(
                        usedGigabytes: used, totalGigabytes: 100, expiresAt: day * (index % 6 == 5 ? 3 : 30 + index),
                        expiryDate: "12-\(10 + index % 20)")
                let failure: Subscription.Failure? =
                    index % 7 == 3 ? .init(reason: index % 2 == 0 ? .timedOut : .httpStatus(403), at: hour * -1) : nil
                return Subscription(name: name, updatedAt: hour * -(index + 1), failure: failure, usage: usage)
            }
        }()
    }

    /// A small deterministic generator (SplitMix64), so the stress data is the same each run.
    private struct SeededRandom {
        var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next(below bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            value ^= value >> 31
            return Int(value % UInt64(bound))
        }
    }
#endif
