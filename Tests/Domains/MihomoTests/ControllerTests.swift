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

    #expect(config.mixedPort > 0)
    #expect(config.mode == "rule")
    #expect(config.logLevel == "info")
    #expect(!config.allowLan)
    #expect(config.bindAddress == "127.0.0.1")
    #expect(!config.tun.enable)
}

@Test func decodesEveryRuleWithItsHitCounts() throws {
    let list = try JSONDecoder().decode(RuleList.self, from: Recorded.body("GET-rules"))
    #expect(list.rules.count == 3)

    let first = try #require(list.rules.first)
    #expect(first.type == "IPCIDR")
    #expect(first.payload == "127.0.0.0/8")
    #expect(first.proxy == "DIRECT")
    #expect(first.index == 0)
    #expect(!first.extra.disabled)
    #expect(first.extra.hitCount == 1)
    #expect(first.extra.hitAt.isEmpty == false, "a rule that matched carries when it did")
    #expect(first.extra.missCount == 0)

    let ruleSet = try #require(list.rules.dropFirst().first)
    #expect(ruleSet.type == "RuleSet")
    #expect(ruleSet.payload == "inline-rules", "a rule set's payload is its provider's name")
    #expect(ruleSet.proxy == "DIRECT")
    #expect(ruleSet.index == 1)
    #expect(ruleSet.extra.hitCount == 0)

    let match = try #require(list.rules.last)
    #expect(match.type == "Match")
    #expect(match.payload == "", "a Match rule has no pattern")
    #expect(match.proxy == "Select")
    #expect(match.index == 2)
    #expect(match.extra.hitCount == 0)
}

@Test func decodesDelayOfOneProxyAndOfAGroup() throws {
    let delay = try JSONDecoder().decode(ProxyDelay.self, from: Recorded.body("GET-proxies-DIRECT-delay"))
    #expect(delay.delay > 0, "a failed test answers 503, so a 200 never carries 0")

    let delays = try JSONDecoder().decode(GroupDelays.self, from: Recorded.body("GET-group-Select-delay"))
    #expect(
        delays.keys.sorted() == ["Auto", "DIRECT", "Fallback"],
        "only the members whose test succeeded are in the map")
    #expect(delays.values.allSatisfy { $0 >= 0 })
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
