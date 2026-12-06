import Foundation
import Mihomo
import Testing

@Test func decodesEveryProxyProviderTheCoreSent() throws {
    let list = try JSONDecoder().decode(ProxyProviderList.self, from: Recorded.body("GET-providers-proxies"))

    #expect(list.providers.keys.sorted() == ["Auto", "Balance", "Fallback", "Select", "default", "inline-provider"])

    let select = try #require(list.providers["Select"])
    #expect(select.name == "Select")
    #expect(select.type == "Proxy")
    #expect(select.vehicleType == "Compatible")
    #expect(select.updatedAt == "0001-01-01T00:00:00Z", "kept as the string mihomo sent")
    #expect(select.proxies.count == 8)
    #expect(select.proxies.contains { $0.isGroup && $0.all != nil }, "the provider lists the groups its members bring")

    let inline = try #require(list.providers["inline-provider"])
    #expect(inline.vehicleType == "Inline")
    #expect(inline.updatedAt.isEmpty == false, "an inline provider loads once at startup")
    let node = try #require(inline.proxies.first)
    #expect(node.name == "socks-node")
    #expect(node.type == "Socks5")
}

@Test func decodesTheRuleProviderTheCoreSent() throws {
    let list = try JSONDecoder().decode(RuleProviderList.self, from: Recorded.body("GET-providers-rules"))

    #expect(list.providers.keys.sorted() == ["inline-rules"])

    let inline = try #require(list.providers["inline-rules"])
    #expect(inline.name == "inline-rules")
    #expect(inline.type == "Rule")
    #expect(inline.vehicleType == "Inline")
    #expect(inline.behavior == "Domain")
    #expect(inline.ruleCount == 3)
}

@Test func missingProviderVehicleTypeFailsLoudly() {
    let broken = #"{"providers": {"X": {"name": "X", "type": "Proxy", "proxies": []}}}"#
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(ProxyProviderList.self, from: Data(broken.utf8))
    }
}
