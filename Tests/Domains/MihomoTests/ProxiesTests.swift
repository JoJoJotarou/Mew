import Foundation
import Mihomo
import Testing

@Test func decodesEveryProxyAndGroupTheCoreSent() throws {
    let snapshot = try JSONDecoder().decode(ProxySnapshot.self, from: Recorded.body("GET-proxies"))

    let select = try #require(snapshot.proxies["Select"])
    #expect(select.isGroup)
    #expect(select.now == "ss-node")
    #expect(
        select.all == [
            "ss-node", "vmess-node", "trojan-node", "hysteria2-node", "Auto", "Fallback", "Balance", "DIRECT",
            "socks-node",
        ],
        "configuration order, then the members its providers bring"
    )
    #expect(select.fixed == nil)

    let auto = try #require(snapshot.proxies["Auto"])
    #expect(auto.type == "URLTest")
    #expect(auto.fixed == nil, "mihomo sends \"\" when nothing is pinned")
    #expect(auto.history.count == 2)

    let balance = try #require(snapshot.proxies["Balance"])
    #expect(balance.isGroup)
    #expect(balance.now == nil)

    let node = try #require(snapshot.proxies["ss-node"])
    #expect(!node.isGroup)
    #expect(!node.udp)
    #expect(node.now == nil && node.all == nil)
    #expect(node.history.allSatisfy { $0.delay == 0 }, "every test of an unreachable node fails")

    let direct = try #require(snapshot.proxies["DIRECT"])
    #expect(direct.udp)
}

@Test func decodesOneGroupAndOneNodeFromTheProxyEndpoints() throws {
    let group = try JSONDecoder().decode(ProxyNode.self, from: Recorded.body("GET-proxies-Select"))
    #expect(group.name == "Select")
    #expect(group.type == "Selector")

    let node = try JSONDecoder().decode(ProxyNode.self, from: Recorded.body("GET-proxies-ss-node"))
    #expect(node.name == "ss-node")
    #expect(node.type == "Shadowsocks")
}

@Test func missingProxiesKeyFailsInsteadOfReturningEmpty() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(ProxySnapshot.self, from: Data("{}".utf8))
    }
}

@Test func missingNodeTypeFailsLoudly() {
    let broken = #"{"proxies": {"X": {"name": "X", "history": []}}}"#
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(ProxySnapshot.self, from: Data(broken.utf8))
    }
}
