import Foundation
import Mihomo
import Testing

@Test func decodesTheCoreVersion() throws {
    let version = try JSONDecoder().decode(CoreVersion.self, from: Recorded.body("GET-version"))

    #expect(version.version == "v1.19.34")
    #expect(version.meta)
}

@Test func decodesTheConfigFieldsMewUses() throws {
    let config = try JSONDecoder().decode(CoreConfigs.self, from: Recorded.body("GET-configs"))

    #expect(config.mixedPort == 49233)
    #expect(config.mode == "rule")
    #expect(config.logLevel == "info")
    #expect(!config.allowLan)
    #expect(config.bindAddress == "127.0.0.1")
    #expect(!config.tun.enable)
}

@Test func decodesEveryRuleWithItsHitCounts() throws {
    let list = try JSONDecoder().decode(RuleList.self, from: Recorded.body("GET-rules"))
    #expect(list.rules.count == 2)

    let first = try #require(list.rules.first)
    #expect(first.type == "IPCIDR")
    #expect(first.payload == "127.0.0.0/8")
    #expect(first.proxy == "DIRECT")
    #expect(first.index == 0)
    #expect(!first.extra.disabled)
    #expect(first.extra.hitCount == 1)
    #expect(first.extra.hitAt == "2026-12-06T10:54:18.123229-08:00", "kept as the string mihomo sent")
    #expect(first.extra.missCount == 0)

    let match = try #require(list.rules.last)
    #expect(match.type == "Match")
    #expect(match.payload == "", "a Match rule has no pattern")
    #expect(match.proxy == "Select")
    #expect(match.index == 1)
    #expect(match.extra.hitCount == 0)
}

@Test func decodesDelayOfOneProxyAndOfAGroup() throws {
    let delay = try JSONDecoder().decode(ProxyDelay.self, from: Recorded.body("GET-proxies-DIRECT-delay"))
    #expect(delay.delay == 1)

    let delays = try JSONDecoder().decode(GroupDelays.self, from: Recorded.body("GET-group-Select-delay"))
    #expect(delays == ["Auto": 1, "DIRECT": 1, "Fallback": 1])
}

@Test func decodesTheMessageOfEveryErrorBody() throws {
    let unauthorized = try JSONDecoder().decode(
        ControllerMessage.self, from: Recorded.body("GET-version.unauthorized"))
    #expect(unauthorized.message == "Unauthorized")

    let missing = try JSONDecoder().decode(ControllerMessage.self, from: Recorded.body("GET-proxies-NoSuchProxy"))
    #expect(missing.message == "Resource not found")

    let unreachable = try JSONDecoder().decode(
        ControllerMessage.self, from: Recorded.body("GET-proxies-DIRECT-delay.unreachable"))
    #expect(unreachable.message == "An error occurred in the delay test")
}

@Test func missingVersionFailsLoudly() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(CoreVersion.self, from: Data(#"{"meta": true}"#.utf8))
    }
}

@Test func missingMixedPortFailsLoudly() {
    let broken = #"{"mode": "rule", "log-level": "info", "allow-lan": false, "tun": {"enable": false}}"#
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(CoreConfigs.self, from: Data(broken.utf8))
    }
}

@Test func missingRulePayloadFailsLoudly() {
    let broken =
        #"{"rules": [{"type": "Match", "proxy": "Select", "extra": {"disabled": false, "hitCount": 0, "hitAt": "", "missCount": 0}}]}"#
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(RuleList.self, from: Data(broken.utf8))
    }
}
