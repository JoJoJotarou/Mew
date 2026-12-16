import AppRoot
import MenuBarFeature
import Mihomo
import Platform
import Runtime
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TUNLifecycleTests {
    @Test(arguments: ["198.18.0.1/99", "198.18.0.2/30", "198.18.0.3/30", "198.18.0.1/32"])
    func rejectsUnusableDNSPeerBeforeWritingSystemDNS(_ address: String) async {
        let helper = MockHelperClient(status: .enabled)
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process, helperClient: helper))
        await model.reloadCore()
        process.startHandler = { _, ports in
            .success(
                MockMihomoClient(
                    configs: CoreConfigs(
                        mixedPort: Int(ports.mixed), mode: "rule", logLevel: "warning", allowLan: false,
                        bindAddress: "127.0.0.1",
                        tun: .init(enable: true, device: "utun7", ipv4Addresses: [address]))))
        }
        await model.takeover.setTUNEnabled(true)
        #expect(helper.publishDNSCalls.isEmpty)
        #expect(!model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice != nil)
        await model.stop()
    }

    @Test func restartWaitsForDNSReleaseBeforeReplacingTheTunnel() async throws {
        let helper = MockHelperClient(status: .enabled, clearDNSHandler: { .failure(.connectionInterrupted) })
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process, helperClient: helper))
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        let previous = try #require(model.core.client as? MockMihomoClient)
        await model.reloadCore()
        #expect(model.core.client as? MockMihomoClient === previous)
        #expect(model.menuBar.takeoverNotice != nil)
        helper.clearDNSHandler = { .success(()) }
        await model.reloadCore()
        #expect(model.core.client as? MockMihomoClient !== previous)
        #expect(helper.publishDNSCalls.count == 2)
        #expect(model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice == nil)
        await model.stop()
    }

    @Test func failedVerificationKeepsDNSReachableUntilCleanupCanBeRetried() async throws {
        let helper = MockHelperClient(status: .enabled, clearDNSHandler: { .failure(.connectionInterrupted) })
        let verifier = MockTUNVerifier(result: .init(interfaceReady: true, routesReady: false, dnsReady: true))
        let model = AppModel(services: .mock(platform: .mock(tunVerifier: verifier), helperClient: helper))
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        #expect(!model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice != nil)
        #expect(try await model.core.client?.configs().tun.enable == true)
        helper.clearDNSHandler = { .success(()) }
        verifier.result = .init(interfaceReady: true, routesReady: true, dnsReady: true)
        await model.takeover.setTUNEnabled(true)
        #expect(helper.clearDNSCount == 2)
        #expect(model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice == nil)
        await model.stop()
    }

    @Test func failedLiveDisableRecoversOrdinaryProxyAndReportsInterruption() async throws {
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process))
        await model.reloadCore()
        await model.takeover.setSystemProxyEnabled(true)
        await model.takeover.setTUNEnabled(true)
        let client = try #require(model.core.client as? MockMihomoClient)
        client.tunHandler = { _ in .failure(.unreachable("lost controller")) }
        await model.takeover.setTUNEnabled(false)
        #expect(process.startCalls.map(\.requiresPrivilegedCore) == [false, true, false])
        #expect(try await model.core.client?.configs().tun.enable == false)
        #expect(!model.menuBar.isTUNOn)
        #expect(model.menuBar.isSystemProxyOn)
        #expect(model.menuBar.takeoverNotice != nil)
        await model.stop()
    }

    @Test func acceptedSwitchWithDisabledReadbackIsReportedAsFailure() async throws {
        let model = AppModel(services: .mock())
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        await model.takeover.setTUNEnabled(false)
        let client = try #require(model.core.client as? MockMihomoClient)
        let disabled = try await client.configs()
        client.configsHandler = { .success(disabled) }
        await model.takeover.setTUNEnabled(true)
        #expect(!model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice != nil)
        #expect(try await model.core.client?.configs().tun.enable == false)
        await model.stop()
    }

    @Test func losingTheRouteWhileRunningRevokesActiveStatus() async throws {
        let verifier = MockTUNVerifier()
        let model = AppModel(services: .mock(platform: .mock(tunVerifier: verifier)))
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        #expect(model.menuBar.isTUNOn)
        verifier.result = .init(interfaceReady: true, routesReady: false, dnsReady: true)
        await model.takeover.recheckTUN()
        #expect(!model.menuBar.isTUNOn)
        #expect(model.menuBar.takeoverNotice != nil)
        #expect(try await model.core.client?.configs().tun.enable == false)
        await model.stop()
    }

    @Test func togglesPreserveThePrivilegedSessionUntilAnActualRestart() async throws {
        let process = MockCoreProcess()
        let model = AppModel(services: .mock(coreProcess: process))
        await model.reloadCore()
        await model.takeover.setSystemProxyEnabled(true)
        #expect(process.startCalls.map(\.requiresPrivilegedCore) == [false])
        await model.takeover.setTUNEnabled(true)
        let client = try #require(model.core.client as? MockMihomoClient)
        #expect(model.menuBar.isTUNOn)
        #expect(process.startCalls.map(\.requiresPrivilegedCore) == [false, true])
        for enabled in [false, true, false] {
            await model.takeover.setTUNEnabled(enabled)
            #expect(model.menuBar.isTUNOn == enabled)
            #expect(model.menuBar.isSystemProxyOn)
            #expect(model.core.client as? MockMihomoClient === client)
            #expect(try await client.configs().tun.enable == enabled)
        }
        await model.reloadCore()
        #expect(process.startCalls.map(\.requiresPrivilegedCore) == [false, true, false])
        #expect(model.core.client as? MockMihomoClient !== client)
        await model.stop()
    }

    @Test(arguments: [
        TUNVerificationResult(interfaceReady: false, routesReady: true, dnsReady: true),
        TUNVerificationResult(interfaceReady: true, routesReady: false, dnsReady: true),
        TUNVerificationResult(interfaceReady: true, routesReady: true, dnsReady: false),
    ])
    func missingTakeoverRollsBackAndPreservesTheWorkingProxy(_ result: TUNVerificationResult) async throws {
        let verifier = MockTUNVerifier(result: result)
        let preferences = MockPreferencesStore()
        let model = AppModel(services: .mock(platform: .mock(preferences: preferences, tunVerifier: verifier)))
        await model.reloadCore()
        await model.takeover.setSystemProxyEnabled(true)
        await model.takeover.setTUNEnabled(true)
        #expect(!model.menuBar.isTUNOn)
        #expect(!preferences[.tunEnabled])
        #expect(model.menuBar.takeoverNotice != nil)
        #expect(model.menuBar.isSystemProxyOn)
        #expect(try await model.core.client?.configs().tun.enable == false)
        await model.stop()
    }

    @Test func dnsCleanupFailureIsVisibleAndCanBeRetried() async throws {
        let helper = MockHelperClient(status: .enabled, clearDNSHandler: { .failure(.connectionInterrupted) })
        let model = AppModel(services: .mock(helperClient: helper))
        await model.reloadCore()
        await model.takeover.setTUNEnabled(true)
        await model.takeover.setTUNEnabled(false)
        #expect(model.menuBar.takeoverNotice != nil)
        #expect(model.menuBar.isTUNOn)
        #expect(try await model.core.client?.configs().tun.enable == true)
        helper.clearDNSHandler = { .success(()) }
        await model.takeover.setTUNEnabled(false)
        #expect(!model.menuBar.isTUNOn)
        #expect(try await model.core.client?.configs().tun.enable == false)
        #expect(model.menuBar.takeoverNotice == nil)
        await model.stop()
    }
}
