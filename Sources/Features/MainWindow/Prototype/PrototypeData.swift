import Foundation

// Raw provider names mirror the menu-bar prototype.
enum PrototypeData {
    static let subscriptionName = "机场 A"
    private static let mainGroup = "节点选择"
    private static let hongKong = "🇭🇰【亚洲】香港01丨直连"
    private static let usNative = "🇺🇸【北美洲】美国01原生丨直连【2x】"

    private static let selected = MainWindowRoute.proxy(group: mainGroup, node: hongKong)
    private static let ai = MainWindowRoute.proxy(group: "🤖 AI 服务", node: usNative)
    private static let media = MainWindowRoute.proxy(group: "📺 流媒体", node: hongKong)
    private static let telegram = MainWindowRoute.proxy(group: "📲 Telegram", node: hongKong)
    private static let social = MainWindowRoute.proxy(group: "📱 社交媒体", node: hongKong)
    private static let google = MainWindowRoute.proxy(group: "🌐 Google 服务", node: hongKong)

    static let rules: [MainWindowRule] = {
        let entries: [(type: String, payload: String, route: MainWindowRoute, hits: Int)] = [
            ("DOMAIN-SUFFIX", "company.internal", .direct, 17),
            ("DOMAIN-SUFFIX", "doubleclick.net", .reject, 9),
            ("DOMAIN-SUFFIX", "google.com", selected, 168),
            ("DOMAIN-SUFFIX", "github.com", selected, 83),
            ("GEOSITE", "openai", ai, 42),
            ("GEOSITE", "anthropic", ai, 8),
            ("GEOSITE", "google", google, 104),
            ("RULE-SET", "youtube", media, 236),
            ("RULE-SET", "netflix", media, 0),
            ("RULE-SET", "spotify", media, 13),
            ("RULE-SET", "telegram", telegram, 27),
            ("RULE-SET", "social-media", social, 52),
            ("DOMAIN-SUFFIX", "icloud.com", .direct, 61),
            ("GEOSITE", "apple", .direct, 29),
            ("RULE-SET", "microsoft", selected, 22),
            ("RULE-SET", "slack", selected, 15),
            ("RULE-SET", "steam", .direct, 0),
            ("RULE-SET", "adblock", .reject, 4),
            ("DOMAIN-SUFFIX", "docker.io", selected, 10),
            ("DOMAIN-SUFFIX", "npmjs.org", selected, 24),
            ("DOMAIN-SUFFIX", "pythonhosted.org", selected, 0),
            ("DOMAIN-SUFFIX", "zoom.us", selected, 6),
            ("DOMAIN-SUFFIX", "bilibili.com", .direct, 39),
            ("DOMAIN-SUFFIX", "qq.com", .direct, 44),
            ("GEOSITE", "cn", .direct, 63),
            ("IP-CIDR", "192.168.0.0/16", .direct, 31),
            ("IP-CIDR", "10.0.0.0/8", .direct, 0),
            ("GEOIP", "LAN", .direct, 2),
            ("GEOIP", "CN", .direct, 74),
            ("MATCH", "", selected, 48),
        ]
        return entries.enumerated().map { index, entry in
            MainWindowRule(
                id: index, type: entry.type, payload: entry.payload, disposition: entry.route,
                hitCount: entry.hits, isOwn: index < 3)
        }
    }()

    private static let endpoints: [(host: String, app: String, ruleType: String, payload: String)] = [
        ("www.google.com:443", "Safari", "DOMAIN-SUFFIX", "google.com"),
        ("api.openai.com:443", "Google Chrome", "GEOSITE", "openai"),
        ("github.com:443", "Code", "DOMAIN-SUFFIX", "github.com"),
        ("i.ytimg.com:443", "Safari", "RULE-SET", "youtube"),
        ("gateway.icloud.com:443", "Mail", "DOMAIN-SUFFIX", "icloud.com"),
        ("api.bilibili.com:443", "Safari", "DOMAIN-SUFFIX", "bilibili.com"),
        ("149.154.167.51:443", "Telegram", "RULE-SET", "telegram"),
        ("pubads.g.doubleclick.net:443", "Google Chrome", "DOMAIN-SUFFIX", "doubleclick.net"),
        ("wss-primary.slack.com:443", "Slack", "RULE-SET", "slack"),
        ("api.anthropic.com:443", "curl", "GEOSITE", "anthropic"),
        ("101.226.4.6:443", "WeChat", "GEOIP", "CN"),
        ("fonts.gstatic.com:443", "Google Chrome", "GEOSITE", "google"),
        ("api.github.com:443", "Code", "DOMAIN-SUFFIX", "github.com"),
        ("rr2---sn-4g5ednll.googlevideo.com:443", "Safari", "RULE-SET", "youtube"),
        ("imap.mail.me.com:993", "Mail", "GEOSITE", "apple"),
        ("open.spotify.com:443", "Spotify", "RULE-SET", "spotify"),
        ("calendar.company.internal:443", "Calendar", "DOMAIN-SUFFIX", "company.internal"),
        ("scontent.cdninstagram.com:443", "Safari", "RULE-SET", "social-media"),
        ("accounts.google.com:443", "Safari", "DOMAIN-SUFFIX", "google.com"),
        ("registry.npmjs.org:443", "node", "DOMAIN-SUFFIX", "npmjs.org"),
        ("api.weixin.qq.com:443", "WeChat", "DOMAIN-SUFFIX", "qq.com"),
        ("oaiusercontent.com:443", "Google Chrome", "GEOSITE", "openai"),
        ("marketplace.visualstudio.com:443", "Code", "RULE-SET", "microsoft"),
        ("www.apple.com:443", "Safari", "GEOSITE", "apple"),
        ("discord.com:443", "Discord", "MATCH", ""),
        ("api.telegram.org:443", "Telegram", "RULE-SET", "telegram"),
        ("www.zhihu.com:443", "Safari", "GEOSITE", "cn"),
        ("registry-1.docker.io:443", "Docker", "DOMAIN-SUFFIX", "docker.io"),
        ("meet.google.com:443", "Google Chrome", "DOMAIN-SUFFIX", "google.com"),
        ("slack-files.com:443", "Slack", "RULE-SET", "slack"),
        ("us04web.zoom.us:443", "zoom.us", "DOMAIN-SUFFIX", "zoom.us"),
        ("192.168.1.1:80", "Safari", "IP-CIDR", "192.168.0.0/16"),
        ("www.youtube.com:443", "Safari", "RULE-SET", "youtube"),
        ("raw.githubusercontent.com:443", "curl", "MATCH", ""),
        ("chatgpt.com:443", "Google Chrome", "GEOSITE", "openai"),
        ("help.apple.com:443", "Safari", "GEOSITE", "apple"),
        ("claude.ai:443", "Google Chrome", "GEOSITE", "anthropic"),
        ("login.microsoftonline.com:443", "Microsoft Outlook", "RULE-SET", "microsoft"),
        ("music.163.com:443", "Safari", "GEOSITE", "cn"),
        ("api.spotify.com:443", "Spotify", "RULE-SET", "spotify"),
        ("outlook.office.com:443", "Microsoft Outlook", "RULE-SET", "microsoft"),
        ("pbs.twimg.com:443", "Safari", "RULE-SET", "social-media"),
        ("drive.google.com:443", "Google Chrome", "DOMAIN-SUFFIX", "google.com"),
        ("push.apple.com:5223", "Mail", "GEOSITE", "apple"),
        ("www.wikipedia.org:443", "Safari", "MATCH", ""),
        ("api.github.com:443", "git", "DOMAIN-SUFFIX", "github.com"),
        ("docs.docker.io:443", "Safari", "DOMAIN-SUFFIX", "docker.io"),
        ("connector.slack.com:443", "Slack", "RULE-SET", "slack"),
        ("m.bilibili.com:443", "Google Chrome", "DOMAIN-SUFFIX", "bilibili.com"),
        ("mtalk.google.com:5228", "Google Chrome", "DOMAIN-SUFFIX", "google.com"),
    ]

    static let initialConnectionCount = 45
    static let initialLogCount = 80

    static func connection(id: Int, age: Int) -> MainWindowConnection {
        let endpoint = endpoints[id % endpoints.count]
        let match = rules.first { $0.type == endpoint.ruleType && $0.payload == endpoint.payload }
        guard let match else { preconditionFailure("Missing fixture rule for \(endpoint.host)") }
        let rule = match.payload.isEmpty ? match.type : "\(match.type),\(match.payload)"
        var row = MainWindowConnection(
            id: id, host: endpoint.host, app: endpoint.app, rule: rule, disposition: match.disposition,
            downloadSpeed: 0, uploadSpeed: 0, downloadTotal: 0, uploadTotal: 0, durationSeconds: age)
        updateRates(&row, tick: 0)
        row.downloadTotal = row.downloadSpeed * age
        row.uploadTotal = row.uploadSpeed * age
        return row
    }

    static func updateRates(_ row: inout MainWindowConnection, tick: Int) {
        let sample = (row.id * 37 + tick * 13) % 67
        let burst = sample % 7 == 0 ? 16 : 1
        if row.disposition == .reject || sample % 11 == 0 {
            row.downloadSpeed = 0
            row.uploadSpeed = 0
        } else {
            row.downloadSpeed = (sample + 2) * 1_197 * burst
            row.uploadSpeed = (sample % 19 + 1) * 673
        }
    }

    static func log(id: Int, connection: MainWindowConnection) -> MainWindowLog {
        let seconds = (14 * 3600 + 26 * 60 + id * 3 / 2) % 86_400
        let time = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        let (level, message): (MainWindowLogLevel, String) =
            switch id % 12 {
            case 1, 5, 9:
                (.debug, "[DNS] resolve api.openai.com A from https://1.1.1.1/dns-query")
            case 4:
                (
                    .warning,
                    "[DNS] resolve www.google.com AAAA from https://1.1.1.1/dns-query: context deadline exceeded"
                )
            case 7:
                (
                    .error,
                    "dial \(mainGroup) (match RuleSet(openai)/api.openai.com:443) to \(usNative) error: i/o timeout"
                )
            default:
                (
                    .info,
                    "[TCP] 192.168.1.5:\(52144 + id % 1024)(\(connection.app)) --> \(connection.host) "
                        + "match \(logRule(connection.rule)) using \(connection.disposition.logTarget)"
                )
            }
        return MainWindowLog(id: id, time: time, level: level, message: message)
    }

    private static func logRule(_ rule: String) -> String {
        let names = [
            "DOMAIN-SUFFIX": "DomainSuffix", "GEOSITE": "GeoSite", "RULE-SET": "RuleSet", "GEOIP": "GeoIP",
            "IP-CIDR": "IPCIDR", "MATCH": "Match",
        ]
        let parts = rule.split(separator: ",", maxSplits: 1).map(String.init)
        let name = names[parts[0]] ?? parts[0]
        return parts.count == 2 ? "\(name)(\(parts[1]))" : name
    }
}
