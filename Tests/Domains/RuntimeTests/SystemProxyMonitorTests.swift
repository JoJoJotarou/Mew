import Foundation
import Runtime
import RuntimeLive
import SystemConfiguration
import Testing

struct SystemProxyMonitorTests {
    @Test func parseProxiesDictionaryAllEnabled() {
        let dict: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPPort as String: 7890,
            kSCPropNetProxiesHTTPSEnable as String: NSNumber(value: 1),
            kSCPropNetProxiesHTTPSProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPSPort as String: NSNumber(value: 7890),
            kSCPropNetProxiesSOCKSEnable as String: true,
            kSCPropNetProxiesSOCKSProxy as String: "127.0.0.1",
            kSCPropNetProxiesSOCKSPort as String: 7890,
            kSCPropNetProxiesExceptionsList as String: ["localhost", "127.0.0.1", "*.local"],
        ]

        let snapshot = LiveSystemProxyMonitor.parseProxiesDictionary(dict)
        #expect(snapshot.httpEnabled)
        #expect(snapshot.httpHost == "127.0.0.1")
        #expect(snapshot.httpPort == 7890)
        #expect(snapshot.httpsEnabled)
        #expect(snapshot.httpsHost == "127.0.0.1")
        #expect(snapshot.httpsPort == 7890)
        #expect(snapshot.socksEnabled)
        #expect(snapshot.socksHost == "127.0.0.1")
        #expect(snapshot.socksPort == 7890)
        #expect(snapshot.bypassDomains == ["localhost", "127.0.0.1", "*.local"])
        #expect(snapshot.matchesApplied(host: "127.0.0.1", port: 7890))
    }

    @Test func parseProxiesDictionaryPartialAndMixedPorts() {
        let dict: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPPort as String: 8080,
            kSCPropNetProxiesHTTPSEnable as String: 1,
            kSCPropNetProxiesHTTPSProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPSPort as String: 8443,
            kSCPropNetProxiesSOCKSEnable as String: 0,
            kSCPropNetProxiesSOCKSProxy as String: "127.0.0.1",
            kSCPropNetProxiesSOCKSPort as String: 1080,
            kSCPropNetProxiesExceptionsList as String: ["localhost", 42, "10.0.0.0/8"] as [Any],
        ]

        let snapshot = LiveSystemProxyMonitor.parseProxiesDictionary(dict)
        #expect(snapshot.httpEnabled)
        #expect(snapshot.httpPort == 8080)
        #expect(snapshot.httpsEnabled)
        #expect(snapshot.httpsPort == 8443)
        #expect(!snapshot.socksEnabled)
        #expect(snapshot.socksPort == 1080)
        #expect(snapshot.bypassDomains == ["localhost", "10.0.0.0/8"])
        #expect(!snapshot.matchesApplied(host: "127.0.0.1", port: 8080))
    }

    @Test func parseProxiesDictionaryDisabledAndMissingOrWrongTypes() {
        #expect(LiveSystemProxyMonitor.parseProxiesDictionary([:]) == SystemProxySnapshot())

        let malformed: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: "1",
            kSCPropNetProxiesHTTPProxy as String: "   ",
            kSCPropNetProxiesHTTPPort as String: "7890",
            kSCPropNetProxiesHTTPSEnable as String: [1],
            kSCPropNetProxiesHTTPSProxy as String: 12345,
            kSCPropNetProxiesHTTPSPort as String: true,
            kSCPropNetProxiesSOCKSEnable as String: 0,
            kSCPropNetProxiesSOCKSProxy as String: "127.0.0.1",
            kSCPropNetProxiesSOCKSPort as String: 70000,
            kSCPropNetProxiesExceptionsList as String: "not-an-array",
        ]

        let snapshot = LiveSystemProxyMonitor.parseProxiesDictionary(malformed)
        #expect(!snapshot.httpEnabled)
        #expect(snapshot.httpHost == nil)
        #expect(snapshot.httpPort == nil)
        #expect(!snapshot.httpsEnabled)
        #expect(snapshot.httpsHost == nil)
        #expect(snapshot.httpsPort == nil)
        #expect(!snapshot.socksEnabled)
        #expect(snapshot.socksHost == "127.0.0.1")
        #expect(snapshot.socksPort == nil)
        #expect(snapshot.bypassDomains.isEmpty)
    }

    @Test func matchesAppliedDetectsExactMatchAndExternalChanges() {
        let base = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: " 127.0.0.1 ",
            httpPort: 7890,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 7890,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 7890,
            bypassDomains: ["localhost"]
        )

        #expect(base.matchesApplied(host: "127.0.0.1", port: 7890))
        #expect(base.matchesApplied(host: " 127.0.0.1 ", port: 7890))
        #expect(!base.matchesApplied(host: "", port: 7890))
        #expect(!base.matchesApplied(host: "127.0.0.1", port: 7891))
        #expect(!base.matchesApplied(host: "::1", port: 7890))

        let ipv6 = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "LOCALHOST",
            httpPort: 7890,
            httpsEnabled: true,
            httpsHost: "localhost",
            httpsPort: 7890,
            socksEnabled: true,
            socksHost: " LocalHost ",
            socksPort: 7890
        )
        #expect(ipv6.matchesApplied(host: "localhost", port: 7890))

        var httpDisabled = base
        httpDisabled.httpEnabled = false
        #expect(!httpDisabled.matchesApplied(host: "127.0.0.1", port: 7890))

        var httpsDisabled = base
        httpsDisabled.httpsEnabled = false
        #expect(!httpsDisabled.matchesApplied(host: "127.0.0.1", port: 7890))

        var socksDisabled = base
        socksDisabled.socksEnabled = false
        #expect(!socksDisabled.matchesApplied(host: "127.0.0.1", port: 7890))

        var socksPortChanged = base
        socksPortChanged.socksPort = 10808
        #expect(!socksPortChanged.matchesApplied(host: "127.0.0.1", port: 7890))

        var httpsHostChanged = base
        httpsHostChanged.httpsHost = "10.0.0.1"
        #expect(!httpsHostChanged.matchesApplied(host: "127.0.0.1", port: 7890))

        var pacEnabled = base
        pacEnabled.autoConfigEnabled = true
        #expect(!pacEnabled.matchesApplied(host: "127.0.0.1", port: 7890))

        var autoDiscoveryEnabled = base
        autoDiscoveryEnabled.autoDiscoveryEnabled = true
        #expect(!autoDiscoveryEnabled.matchesApplied(host: "127.0.0.1", port: 7890))

        let pacDict: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPPort as String: 7890,
            kSCPropNetProxiesHTTPSEnable as String: 1,
            kSCPropNetProxiesHTTPSProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPSPort as String: 7890,
            kSCPropNetProxiesSOCKSEnable as String: 1,
            kSCPropNetProxiesSOCKSProxy as String: "127.0.0.1",
            kSCPropNetProxiesSOCKSPort as String: 7890,
            kSCPropNetProxiesProxyAutoConfigEnable as String: 1,
        ]
        let parsedPAC = LiveSystemProxyMonitor.parseProxiesDictionary(pacDict)
        #expect(parsedPAC.autoConfigEnabled)
        #expect(!parsedPAC.autoDiscoveryEnabled)
        #expect(!parsedPAC.matchesApplied(host: "127.0.0.1", port: 7890))

        let autoDiscoveryDict: [String: Any] = [
            kSCPropNetProxiesHTTPEnable as String: 1,
            kSCPropNetProxiesHTTPProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPPort as String: 7890,
            kSCPropNetProxiesHTTPSEnable as String: 1,
            kSCPropNetProxiesHTTPSProxy as String: "127.0.0.1",
            kSCPropNetProxiesHTTPSPort as String: 7890,
            kSCPropNetProxiesSOCKSEnable as String: 1,
            kSCPropNetProxiesSOCKSProxy as String: "127.0.0.1",
            kSCPropNetProxiesSOCKSPort as String: 7890,
            kSCPropNetProxiesProxyAutoDiscoveryEnable as String: 1,
        ]
        let parsedAutoDiscovery = LiveSystemProxyMonitor.parseProxiesDictionary(autoDiscoveryDict)
        #expect(!parsedAutoDiscovery.autoConfigEnabled)
        #expect(parsedAutoDiscovery.autoDiscoveryEnabled)
        #expect(!parsedAutoDiscovery.matchesApplied(host: "127.0.0.1", port: 7890))
    }

    @Test func mockSystemProxyMonitorEmitCancellationAndSubscriberCount() async {
        let initial = SystemProxySnapshot(httpEnabled: true, httpHost: "127.0.0.1", httpPort: 7890)
        let monitor = MockSystemProxyMonitor(initialSnapshot: initial)
        #expect(monitor.currentSnapshot() == initial)
        #expect(monitor.subscriberCount == 0)

        let task1 = Self.collectChanges(from: monitor.changes)
        let task2 = Self.collectChanges(from: monitor.changes, limit: 1)
        let cancelledTask = Self.collectChanges(from: monitor.changes)
        #expect(monitor.subscriberCount == 3)

        cancelledTask.cancel()
        let cancelledItems = await cancelledTask.value
        #expect(cancelledItems.isEmpty)
        #expect(monitor.subscriberCount == 2)

        let update1 = SystemProxySnapshot(
            httpEnabled: true,
            httpHost: "127.0.0.1",
            httpPort: 7891,
            httpsEnabled: true,
            httpsHost: "127.0.0.1",
            httpsPort: 7891,
            socksEnabled: true,
            socksHost: "127.0.0.1",
            socksPort: 7891
        )
        monitor.emit(update1)
        #expect(monitor.currentSnapshot() == update1)

        // task2 stops after 1 item; its stream terminates and unregisters deterministically.
        let received2 = await task2.value
        #expect(received2 == [update1])
        #expect(monitor.subscriberCount == 1)

        monitor.emit(nil)
        #expect(monitor.currentSnapshot() == nil)

        monitor.finish()
        #expect(monitor.subscriberCount == 0)

        let received1 = await task1.value
        #expect(received1 == [update1, nil])

        // Subscribing after finish completes immediately and keeps subscriberCount at 0.
        var postFinishCount = 0
        for await _ in monitor.changes {
            postFinishCount += 1
        }
        #expect(postFinishCount == 0)
        #expect(monitor.subscriberCount == 0)
    }

    private static func collectChanges(
        from stream: AsyncStream<SystemProxySnapshot?>,
        limit: Int? = nil
    ) -> Task<[SystemProxySnapshot?], Never> {
        Task {
            var received: [SystemProxySnapshot?] = []
            for await item in stream {
                received.append(item)
                if let limit, received.count == limit {
                    break
                }
            }
            return received
        }
    }
}
