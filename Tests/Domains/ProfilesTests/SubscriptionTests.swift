import Foundation
import Profiles
import Testing

struct HeaderCase: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let headers: [String: String]
    let usage: SubscriptionUsage?
    let updateInterval: TimeInterval?
    let serverName: String?

    init(
        testDescription: String,
        headers: [String: String],
        usage: SubscriptionUsage? = nil,
        updateInterval: TimeInterval? = nil,
        serverName: String? = nil
    ) {
        self.testDescription = testDescription
        self.headers = headers
        self.usage = usage
        self.updateInterval = updateInterval
        self.serverName = serverName
    }
}

private let headerCases: [HeaderCase] = [
    HeaderCase(
        testDescription: "spaces, an empty expire",
        headers: ["subscription-userinfo": "upload=120027199773; download=511065147953; total=1099511627776; expire="],
        usage: SubscriptionUsage(upload: 120_027_199_773, download: 511_065_147_953, total: 1_099_511_627_776)),
    HeaderCase(
        testDescription: "header name in another case, an expiry",
        headers: ["Subscription-Userinfo": "upload=1; download=2; total=3; expire=1735689600"],
        usage: SubscriptionUsage(
            upload: 1, download: 2, total: 3, expire: Date(timeIntervalSince1970: 1_735_689_600))),
    HeaderCase(
        testDescription: "no spaces, field names in capitals, a trailing semicolon",
        headers: ["SUBSCRIPTION-USERINFO": "Upload=1;DOWNLOAD=2;total=3;"],
        usage: SubscriptionUsage(upload: 1, download: 2, total: 3)),
    HeaderCase(
        testDescription: "scientific notation and decimals",
        headers: ["subscription-userinfo": "upload=1.5E3; download=2.0; total=1.099511627776e12"],
        usage: SubscriptionUsage(upload: 1_500, download: 2, total: 1_099_511_627_776)),
    HeaderCase(
        testDescription: "fields missing or garbled read as missing",
        headers: ["subscription-userinfo": "upload=abc; download; total=-5; expire=soon; extra=1; download =7"],
        usage: SubscriptionUsage(download: 7)),
    HeaderCase(
        testDescription: "a hexadecimal float reads as missing",
        headers: ["subscription-userinfo": "total=10; expire=0x1p3; upload=inf; download=nan"],
        usage: SubscriptionUsage(total: 10)),
    HeaderCase(
        testDescription: "expire 0 is no expiry",
        headers: ["subscription-userinfo": "total=10; expire=0"],
        usage: SubscriptionUsage(total: 10)),
    HeaderCase(
        testDescription: "an update interval in hours",
        headers: ["Profile-Update-Interval": " 12 "],
        updateInterval: 12 * 3_600),
    HeaderCase(
        testDescription: "update intervals outside an hour to a week read as missing",
        headers: ["profile-update-interval": "0", "subscription-userinfo": ""],
        usage: SubscriptionUsage()),
    HeaderCase(
        testDescription: "a garbled update interval reads as missing",
        headers: ["profile-update-interval": "1.5"]),
    HeaderCase(
        testDescription: "a week is the longest interval",
        headers: ["profile-update-interval": "169"]),
]

private let dispositionCases: [(description: String, headers: [String: String], expected: String?)] = [
    (
        "RFC 5987 UTF-8 filename*",
        ["Content-Disposition": "attachment; filename*=UTF-8''%E7%9A%AE%E5%8D%A1%E4%B8%98%E4%BA%91.yaml"],
        "皮卡丘云"
    ),
    (
        "quoted filename with .yml extension",
        ["content-disposition": "attachment; filename=\"My Airport.yml\""],
        "My Airport"
    ),
    (
        "filename* wins over filename regardless of order",
        ["Content-Disposition": "attachment; filename=fallback.yaml; filename*=utf-8''Preferred.yaml"],
        "Preferred"
    ),
    (
        "percent-encoded UTF-8 inside quoted filename=",
        ["Content-Disposition": "attachment; filename=\"%E6%9C%BA%E5%9C%BA.yaml\""],
        "机场"
    ),
    (
        "path traversal with forward slashes",
        ["Content-Disposition": "attachment; filename=\"../../evil/Name.yaml\""],
        "Name"
    ),
    (
        "path traversal with backslashes",
        ["Content-Disposition": "attachment; filename=\"..\\\\..\\\\evil\\\\Name.txt\""],
        "Name"
    ),
    (
        "percent-encoded path traversal",
        ["Content-Disposition": "attachment; filename*=UTF-8''..%2F..%2Fevil%2FName.conf"],
        "Name"
    ),
    (
        "semicolon inside quoted filename is preserved",
        ["Content-Disposition": "attachment; filename=\"Alpha;Beta.CONF\""],
        "Alpha;Beta"
    ),
    (
        "only one trailing extension is stripped",
        ["Content-Disposition": "attachment; filename=\"My.Plan.yaml.yaml\""],
        "My.Plan.yaml"
    ),
    (
        "quoted RFC 5987 with language tag",
        ["CONTENT-DISPOSITION": "attachment; FILENAME*=\"utf-8'en'Tokyo%20Node.YAML\""],
        "Tokyo Node"
    ),
    (
        "escaped quotes in filename",
        ["Content-Disposition": "attachment; filename=\"Foo \\\"Bar\\\".txt\""],
        "Foo \"Bar\""
    ),
    (
        "escaped quotes in quoted filename*",
        ["Content-Disposition": "attachment; filename*=\"utf-8'en'Foo%20\\\"Bar\\\".yaml\""],
        "Foo \"Bar\""
    ),
    (
        "malformed filename* falls back to plain filename",
        ["Content-Disposition": "attachment; filename=Fallback.yaml; filename*=bogus"],
        "Fallback"
    ),
    (
        "invalid UTF-8 percent sequence in filename* falls back to plain filename",
        ["Content-Disposition": "attachment; filename=Fallback.yaml; filename*=UTF-8''%FF%FE"],
        "Fallback"
    ),
    (
        "control characters are stripped from server name",
        ["Content-Disposition": "attachment; filename*=UTF-8''Line1%0A%0D%09%00Line2.yaml"],
        "Line1Line2"
    ),
    (
        "overlong server name is capped at 128 characters",
        ["Content-Disposition": "attachment; filename*=UTF-8''\(String(repeating: "a", count: 200)).yaml"],
        String(repeating: "a", count: 128)
    ),
    (
        "literal percent without hex escapes stays intact",
        ["Content-Disposition": "attachment; filename=\"100% Fast.yaml\""],
        "100% Fast"
    ),
    (
        "empty filename is nil",
        ["Content-Disposition": "attachment; filename=\"   \""],
        nil
    ),
    (
        "extension-only .yaml is nil",
        ["Content-Disposition": "attachment; filename=\".yaml\""],
        nil
    ),
    (
        "extension-only filename* is nil",
        ["Content-Disposition": "attachment; filename*=UTF-8''%20.YML%20"],
        nil
    ),
    (
        "missing Content-Disposition header is nil",
        ["profile-update-interval": "12"],
        nil
    ),
]

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let minute: TimeInterval = 60
private let hour: TimeInterval = 3_600

private func subscription(
    updateInterval: TimeInterval? = nil, serverUpdateInterval: TimeInterval? = nil, lastUpdated: Date? = nil,
    failures: Int = 0
) -> Subscription {
    var subscription = Subscription(
        id: "sub", name: "Sub", url: URL(string: "https://example.com/sub")!, updateInterval: updateInterval)
    subscription.serverUpdateInterval = serverUpdateInterval
    subscription.lastUpdated = lastUpdated
    if failures > 0 {
        subscription.lastFailure = SubscriptionFailure(date: epoch, reason: .timedOut)
        subscription.consecutiveFailures = failures
    }
    return subscription
}

struct SubscriptionTests {
    @Test(arguments: headerCases)
    func readsTheServersHeaders(_ example: HeaderCase) {
        let headers = SubscriptionHeaders(example.headers)
        #expect(headers.usage == example.usage)
        #expect(headers.updateInterval == example.updateInterval)
        #expect(headers.serverName == example.serverName)
    }

    @Test(arguments: dispositionCases)
    func parsesContentDispositionServerName(description: String, headers: [String: String], expected: String?) {
        let parsed = SubscriptionHeaders(headers)
        #expect(parsed.serverName == expected, Comment(rawValue: description))
    }

    /// Retries start at 5 minutes and triple, up to the update interval or 6 hours.
    @Test(
        arguments: [
            (24 * hour, [5, 15, 45, 135, 360, 360]),
            (1 * hour, [5, 15, 45, 60, 60, 60]),
            // An hour at least, however short the interval set.
            (0, [5, 15, 45, 60, 60, 60]),
            (-hour, [5, 15, 45, 60, 60, 60]),
        ] as [(TimeInterval, [TimeInterval])])
    func backsOffAfterFailures(interval: TimeInterval, minutes: [TimeInterval]) {
        let delays = (1...minutes.count).map { failures in
            subscription(updateInterval: interval, failures: failures).nextUpdate(now: epoch)
                .timeIntervalSince(epoch)
        }
        #expect(delays == minutes.map { $0 * minute })
    }

    /// A hand-edited count cannot stall the computation.
    @Test(.timeLimit(.minutes(1)))
    func theLongestRunOfFailuresWaitsSixHours() {
        #expect(subscription(failures: Int.max).retryDelay == 6 * hour)
    }

    @Test func updatesOnTheIntervalAfterASuccess() {
        let updated = epoch.addingTimeInterval(-hour)
        // Never updated: now.
        #expect(subscription().nextUpdate(now: epoch) == epoch)
        // The user's interval wins over the server's, which wins over a day.
        #expect(
            subscription(updateInterval: 2 * hour, serverUpdateInterval: 6 * hour, lastUpdated: updated)
                .nextUpdate(now: epoch) == updated.addingTimeInterval(2 * hour))
        #expect(
            subscription(serverUpdateInterval: 6 * hour, lastUpdated: updated).nextUpdate(now: epoch)
                == updated.addingTimeInterval(6 * hour))
        #expect(subscription(lastUpdated: updated).nextUpdate(now: epoch) == updated.addingTimeInterval(24 * hour))
        // At most one update an hour.
        #expect(
            subscription(updateInterval: 0, lastUpdated: updated).nextUpdate(now: epoch)
                == updated.addingTimeInterval(hour))
        // A clock moved back counts from now rather than waiting out the gap.
        let earlier = epoch.addingTimeInterval(-48 * hour)
        #expect(subscription(lastUpdated: epoch).nextUpdate(now: earlier) == earlier.addingTimeInterval(24 * hour))
        #expect(
            subscription(failures: 1).nextUpdate(now: earlier) == earlier.addingTimeInterval(5 * minute))
    }
}
