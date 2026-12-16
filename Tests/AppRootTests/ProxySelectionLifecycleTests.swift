import AppRoot
import Foundation
import MenuBarFeature
import Mihomo
import Platform
import Profiles
import Runtime
import SubscriptionsFeature
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct ProxySelectionLifecycleTests {
    @Test func switchingTUNRestoresSelectionsBeforeReportingReady() async throws {
        let model = try SelectionLifecycleFixture().makeModel()
        await model.reloadCore()
        await model.session.refreshProxies()
        model.menuBar.selectMember("Node B", inGroup: "Pick")
        await settle { model.session.nodesByName["Pick"]?.now == "Node B" }
        model.menuBar.selectMember("Node B", inGroup: "Auto")
        await settle { model.session.nodesByName["Auto"]?.fixed == "Node B" }

        for enabled in [true, false, true, false] {
            await model.takeover.setTUNEnabled(enabled)
            #expect(model.menuBar.isTUNOn == enabled)
            #expect(model.session.nodesByName["Pick"]?.now == "Node B")
            #expect(model.session.nodesByName["Auto"]?.fixed == "Node B")
        }
        await model.reloadCore()
        #expect(model.session.nodesByName["Pick"]?.now == "Node B")
        #expect(model.session.nodesByName["Auto"]?.fixed == "Node B")
        await model.stop()
    }

    @Test func explicitSelectorAndAutomaticPinSurviveAppRelaunch() async throws {
        let fixture = try SelectionLifecycleFixture()
        let firstLaunch = fixture.makeModel()
        await firstLaunch.reloadCore()
        await firstLaunch.session.refreshProxies()

        firstLaunch.menuBar.selectMember("Node B", inGroup: "Pick")
        await settle { firstLaunch.session.nodesByName["Pick"]?.now == "Node B" }
        #expect(firstLaunch.session.nodesByName["Pick"]?.now == "Node B")
        firstLaunch.menuBar.selectMember("Node B", inGroup: "Auto")
        await settle { firstLaunch.session.nodesByName["Auto"]?.fixed == "Node B" }
        #expect(firstLaunch.session.nodesByName["Auto"]?.fixed == "Node B")
        await firstLaunch.stop()

        let secondLaunch = fixture.makeModel()
        await secondLaunch.reloadCore()
        await secondLaunch.session.refreshProxies()

        #expect(secondLaunch.session.nodesByName["Pick"]?.now == "Node B")
        #expect(secondLaunch.session.nodesByName["Auto"]?.fixed == "Node B")
        await secondLaunch.stop()
    }

    @Test func switchingSubscriptionsRestoresEachSubscriptionsOwnChoices() async throws {
        let fixture = try SelectionLifecycleFixture()
        let model = fixture.makeModel()
        await model.reloadCore()
        await model.session.refreshProxies()
        model.subscriptions.load()

        model.menuBar.selectMember("Node B", inGroup: "Pick")
        await settle { model.session.nodesByName["Pick"]?.now == "Node B" }
        model.menuBar.selectMember("Node B", inGroup: "Auto")
        await settle { model.session.nodesByName["Auto"]?.fixed == "Node B" }

        model.menuBar.selectSubscription("sub-b")
        await settle { model.core.state.profileID == "sub-b" && model.session.nodesByName["Pick"] != nil }
        await model.session.refreshProxies()

        #expect(model.core.state.profileID == "sub-b")
        #expect(model.session.nodesByName["Pick"]?.now == "Node A")
        #expect(model.session.nodesByName["Auto"]?.fixed == nil)
        model.menuBar.selectMember("Node A", inGroup: "Auto")
        await settle { model.session.nodesByName["Auto"]?.fixed == "Node A" }
        #expect(model.session.nodesByName["Auto"]?.fixed == "Node A")

        model.menuBar.selectSubscription("sub-a")
        await settle { model.core.state.profileID == "sub-a" && model.session.nodesByName["Pick"] != nil }
        await model.session.refreshProxies()

        #expect(model.core.state.profileID == "sub-a")
        #expect(model.session.nodesByName["Pick"]?.now == "Node B")
        #expect(model.session.nodesByName["Auto"]?.fixed == "Node B")

        model.menuBar.selectSubscription("sub-b")
        await settle { model.core.state.profileID == "sub-b" && model.session.nodesByName["Pick"] != nil }
        await model.session.refreshProxies()

        #expect(model.session.nodesByName["Pick"]?.now == "Node A")
        #expect(model.session.nodesByName["Auto"]?.fixed == "Node A")
        await model.stop()
    }

    @Test func unpinSurvivesRelaunchAndClearsTheCoresStalePin() async throws {
        let fixture = try SelectionLifecycleFixture(initialPin: "Node A")
        let firstLaunch = fixture.makeModel()
        await firstLaunch.reloadCore()
        await firstLaunch.session.refreshProxies()
        #expect(firstLaunch.session.nodesByName["Auto"]?.fixed == "Node A")

        firstLaunch.menuBar.selectMember("Node B", inGroup: "Auto")
        await settle { firstLaunch.session.nodesByName["Auto"]?.fixed == "Node B" }
        #expect(firstLaunch.session.nodesByName["Auto"]?.fixed == "Node B")
        firstLaunch.menuBar.unpinGroup("Auto")
        await settle { firstLaunch.session.nodesByName["Auto"]?.fixed == nil }
        #expect(firstLaunch.session.nodesByName["Auto"]?.fixed == nil)
        #expect(firstLaunch.session.nodesByName["Auto"]?.now == "Node A")
        await firstLaunch.stop()

        let secondLaunch = fixture.makeModel()
        await secondLaunch.reloadCore()
        await secondLaunch.session.refreshProxies()

        #expect(secondLaunch.session.nodesByName["Auto"]?.fixed == nil)
        #expect(secondLaunch.session.nodesByName["Auto"]?.now == "Node A")
        await secondLaunch.stop()
    }

    private func settle(_ predicate: () -> Bool) async {
        for _ in 0..<1000 {
            if predicate() { return }
            await Task.yield()
        }
        #expect(predicate())
    }
}

@MainActor
private struct SelectionLifecycleFixture {
    let preferences = MockPreferencesStore(values: ["activeSubscriptionID": "sub-a"])
    let store: MockSubscriptionStore
    let initialPin: String?

    init(initialPin: String? = nil) throws {
        self.initialPin = initialPin
        let yaml = Data(
            """
            proxies:
              - {name: Node A, type: direct}
              - {name: Node B, type: direct}
            proxy-groups:
              - {name: Pick, type: select, proxies: [Node A, Node B]}
              - {name: Auto, type: url-test, proxies: [Node A, Node B]}
            rules:
              - MATCH,Pick
            """.utf8)
        store = MockSubscriptionStore(
            subscriptions: [
                Subscription(id: "sub-a", name: "First", url: try #require(URL(string: "https://example.com/a"))),
                Subscription(id: "sub-b", name: "Second", url: try #require(URL(string: "https://example.com/b"))),
            ],
            texts: ["sub-a": yaml, "sub-b": yaml]
        )
    }

    func makeModel() -> AppModel {
        let initialPin = initialPin
        let process = MockCoreProcess(startHandler: { configuration, ports in
            let client = Self.makeClient(initialPin: initialPin)
            client.configsResult = MockCoreProcess.configs(for: configuration, ports: ports)
            return .success(client)
        })
        return AppModel(
            services: .mock(
                platform: .mock(preferences: preferences),
                subscriptionStore: store,
                coreProcess: process
            ))
    }

    nonisolated private static func makeClient(initialPin: String?) -> MockMihomoClient {
        let members = ["Node A", "Node B"]
        let snapshot = OSAllocatedUnfairLock(
            initialState: ProxySnapshot(proxies: [
                "Pick": ProxyNode(
                    name: "Pick", type: "Selector", history: [], now: "Node A", all: members, fixed: nil),
                "Auto": ProxyNode(
                    name: "Auto", type: "URLTest", history: [], now: initialPin ?? "Node A", all: members,
                    fixed: initialPin),
                "Node A": ProxyNode(name: "Node A", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
                "Node B": ProxyNode(name: "Node B", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
            ]))
        return MockMihomoClient(
            proxiesHandler: { .success(snapshot.withLock { $0 }) },
            selectHandler: { member, name in
                snapshot.withLock { snapshot in
                    guard let group = snapshot.proxies[name], group.all?.contains(member) == true else {
                        return .failure(.rejected(status: 400, message: "Unknown proxy selection"))
                    }
                    var proxies = snapshot.proxies
                    proxies[name] = ProxyNode(
                        name: name, type: group.type, history: group.history, now: member, all: group.all,
                        fixed: group.type == "Selector" ? nil : member)
                    snapshot = ProxySnapshot(proxies: proxies)
                    return .success(())
                }
            },
            unpinHandler: { name in
                snapshot.withLock { snapshot in
                    guard let group = snapshot.proxies[name], group.type == "URLTest" else {
                        return .failure(.rejected(status: 400, message: "Unknown automatic group"))
                    }
                    var proxies = snapshot.proxies
                    proxies[name] = ProxyNode(
                        name: name, type: group.type, history: group.history, now: "Node A", all: group.all,
                        fixed: nil)
                    snapshot = ProxySnapshot(proxies: proxies)
                    return .success(())
                }
            }
        )
    }
}

extension CoreState {
    fileprivate var profileID: String? {
        guard case .running(let info) = self, case .subscription(let id, _) = info.profile else { return nil }
        return id
    }
}
