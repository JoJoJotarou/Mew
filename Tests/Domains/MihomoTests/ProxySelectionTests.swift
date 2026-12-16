import Mihomo
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct ProxySelectionTests {
    @Test func explicitChoicesSurviveNewSessionAndStayWithTheirSubscription() async throws {
        let memory = SelectionMemory()
        let firstClient = MockMihomoClient(proxies: snapshot())
        let first = memory.session()
        first.attach(client: firstClient, subscriptionID: "first")
        await first.refreshProxies()
        try await first.select("b", in: "Proxy")
        try await first.select("b", in: "GLOBAL")
        try await first.select("b", in: "Auto")
        first.detach()

        let secondClient = MockMihomoClient(proxies: snapshot())
        let second = memory.session()
        defer { second.detach() }
        second.attach(client: secondClient, subscriptionID: "other")
        await second.refreshProxies()
        #expect(secondClient.selectCalls.isEmpty)

        second.attach(client: secondClient, subscriptionID: "first")
        await second.refreshProxies()
        #expect(Set(secondClient.selectCalls.map { "\($0.group)=\($0.proxy)" }) == ["Proxy=b", "GLOBAL=b", "Auto=b"])
    }

    @Test func automaticWinnerDoesNotBecomePinnedAndUnpinSurvivesRestart() async throws {
        let memory = SelectionMemory()
        let first = memory.session()
        let client = MockMihomoClient(proxies: snapshot())
        first.attach(client: client, subscriptionID: "subscription")
        await first.refreshProxies()
        #expect(client.selectCalls.isEmpty)
        try await first.select("b", in: "Auto")
        try await first.unpin(group: "Auto")
        first.detach()

        let restarted = memory.session()
        let restartedClient = MockMihomoClient(proxies: snapshot(fixed: "b"))
        defer { restarted.detach() }
        restarted.attach(client: restartedClient, subscriptionID: "subscription")
        await restarted.refreshProxies()
        #expect(restartedClient.selectCalls.isEmpty)
        #expect(restartedClient.unpinCalls == ["Auto"])
    }

    @Test func removedGroupsMembersAndChangedTypesAreSkipped() async {
        let memory = SelectionMemory()
        memory.values["subscription"] = [
            "Missing": .selected("b"), "Proxy": .selected("removed"),
            "Balance": .selected("b"), "GLOBAL": .selected("b"),
            "Auto": .automatic,
        ]
        let client = MockMihomoClient(proxies: snapshot())
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        #expect(client.selectCalls == [.init(proxy: "b", group: "GLOBAL")])
        #expect(client.unpinCalls.isEmpty)
    }

    @Test func failedSelectionDoesNotReplaceDurableChoice() async throws {
        let memory = SelectionMemory()
        let client = MockMihomoClient(proxies: snapshot())
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        try await session.select("a", in: "Proxy")
        client.selectHandler = { _, _ in .failure(.rejected(status: 400, message: "invalid")) }
        await #expect(throws: MihomoError.rejected(status: 400, message: "invalid")) {
            try await session.select("b", in: "Proxy")
        }
        #expect(memory.values["subscription"]?["Proxy"] == .selected("a"))
    }

    @Test(arguments: [false, true])
    func pendingSelectionCannotBeSavedUnderTheNextSubscription(unpin: Bool) async throws {
        let memory = SelectionMemory()
        let client = MockMihomoClient(proxies: snapshot())
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "first")
        await session.refreshProxies()
        let gate = SelectionGate()
        client.selectHandler = { _, _ in await gate.wait() }
        client.unpinHandler = { _ in await gate.wait() }
        var entered = gate.entered.makeAsyncIterator()
        let selection = Task {
            if unpin {
                try await session.unpin(group: "Auto")
            } else {
                try await session.select("b", in: "Proxy")
            }
        }
        _ = await entered.next()
        session.attach(client: MockMihomoClient(proxies: snapshot()), subscriptionID: "second")
        gate.finish()
        await #expect(throws: MihomoError.cancelled) { try await selection.value }
        #expect(memory.values.isEmpty)
    }

    @Test func overlappingChoicesReachTheCoreInUserOrder() async throws {
        let memory = SelectionMemory()
        let client = MockMihomoClient(proxies: snapshot())
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        let gate = SelectionGate()
        client.selectHandler = { proxy, _ in
            if proxy == "a" { return await gate.wait() }
            return .success(())
        }
        var entered = gate.entered.makeAsyncIterator()
        let first = Task { try await session.select("a", in: "Proxy") }
        _ = await entered.next()
        let second = Task { try await session.select("b", in: "Proxy") }
        await Task.yield()
        gate.finish()
        try await first.value
        try await second.value
        #expect(client.selectCalls.map(\.proxy) == ["a", "b"])
        #expect(memory.values["subscription"]?["Proxy"] == .selected("b"))
    }

    @Test func userChoiceWinsOverAnInFlightRestore() async throws {
        let memory = SelectionMemory()
        memory.values["subscription"] = ["Proxy": .selected("b")]
        let client = MockMihomoClient(proxies: snapshot())
        let gate = SelectionGate()
        client.selectHandler = { proxy, _ in
            if proxy == "b" { return await gate.wait() }
            return .success(())
        }
        var entered = gate.entered.makeAsyncIterator()
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        _ = await entered.next()
        let choice = Task { try await session.select("a", in: "Proxy") }
        await Task.yield()
        gate.finish()
        try await choice.value
        #expect(client.selectCalls.map(\.proxy) == ["b", "a"])
        #expect(memory.values["subscription"]?["Proxy"] == .selected("a"))
    }

    @Test func oneStaleCoreGroupDoesNotBlockOtherChoicesOrTheSnapshot() async {
        let memory = SelectionMemory()
        memory.values["subscription"] = ["Auto": .pinned("b"), "Proxy": .selected("b")]
        let client = MockMihomoClient(proxies: snapshot())
        client.selectHandler = { _, group in
            group == "Auto" ? .failure(.rejected(status: 404, message: "group changed")) : .success(())
        }
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        #expect(client.selectCalls.map(\.group) == ["Auto", "Proxy"])
        #expect(session.proxies == snapshot())
    }

    @Test(arguments: [false, true])
    func acknowledgedChoiceSurvivesCallerCancellation(unpin: Bool) async throws {
        let memory = SelectionMemory()
        let client = MockMihomoClient(proxies: snapshot(fixed: "b"))
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        let gate = SelectionGate()
        client.selectHandler = { _, _ in await gate.wait() }
        client.unpinHandler = { _ in await gate.wait() }
        var entered = gate.entered.makeAsyncIterator()
        let choice = Task {
            if unpin {
                try await session.unpin(group: "Auto")
            } else {
                try await session.select("b", in: "Proxy")
            }
        }
        _ = await entered.next()
        choice.cancel()
        gate.finish()
        _ = await choice.result
        #expect(memory.values["subscription"]?[unpin ? "Auto" : "Proxy"] == (unpin ? .automatic : .selected("b")))
    }

    @Test(arguments: [400, 404])
    func permanentRefusalIsNotRetriedOnEveryRefresh(status: Int) async {
        let memory = SelectionMemory()
        memory.values["subscription"] = ["Proxy": .selected("b")]
        let client = MockMihomoClient(proxies: snapshot())
        client.selectHandler = { _, _ in .failure(.rejected(status: status, message: "invalid")) }
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        await session.refreshProxies()
        #expect(client.selectCalls.map(\.group) == ["Proxy"])
    }

    @Test func missingGroupDoesNotReturnAsAnUnexpectedRestoreLaterInTheAttachment() async {
        let memory = SelectionMemory()
        memory.values["subscription"] = ["Missing": .selected("b")]
        let client = MockMihomoClient(proxies: snapshot())
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        var changed = snapshot().proxies
        changed["Missing"] = group("Missing", type: "Selector")
        client.proxiesResult = ProxySnapshot(proxies: changed)
        await session.refreshProxies()
        #expect(client.selectCalls.isEmpty)
    }

    @Test func transientFailureRetriesOnTheNextRefresh() async {
        let memory = SelectionMemory()
        memory.values["subscription"] = ["Proxy": .selected("b")]
        let client = MockMihomoClient(proxies: snapshot())
        client.selectHandler = { _, _ in .failure(.unreachable("connection reset")) }
        let session = memory.session()
        defer { session.detach() }
        session.attach(client: client, subscriptionID: "subscription")
        await session.refreshProxies()
        client.selectHandler = nil
        await session.refreshProxies()
        await session.refreshProxies()
        #expect(client.selectCalls.map(\.group) == ["Proxy", "Proxy"])
    }

    @Test(arguments: ["URLTest", "Fallback"])
    func selectorChoiceDoesNotBecomeAPinWhenItsGroupChangesType(type: String) async throws {
        let memory = SelectionMemory()
        let first = memory.session()
        first.attach(client: MockMihomoClient(proxies: snapshot()), subscriptionID: "subscription")
        await first.refreshProxies()
        try await first.select("b", in: "Proxy")
        first.detach()
        var changed = snapshot().proxies
        changed["Proxy"] = group("Proxy", type: type)
        let client = MockMihomoClient(proxies: ProxySnapshot(proxies: changed))
        let restarted = memory.session()
        defer { restarted.detach() }
        restarted.attach(client: client, subscriptionID: "subscription")
        await restarted.refreshProxies()
        #expect(client.selectCalls.isEmpty)
    }

    @Test(arguments: ["URLTest", "Fallback"])
    func automaticPinRestoresOnlyInAutomaticGroups(type: String) async throws {
        let memory = SelectionMemory()
        var original = snapshot().proxies
        original["Auto"] = group("Auto", type: type)
        let first = memory.session()
        first.attach(
            client: MockMihomoClient(proxies: ProxySnapshot(proxies: original)), subscriptionID: "subscription")
        await first.refreshProxies()
        try await first.select("b", in: "Auto")
        first.detach()
        #expect(memory.values["subscription"]?["Auto"] == .pinned("b"))

        let client = MockMihomoClient(proxies: ProxySnapshot(proxies: original))
        let restarted = memory.session()
        defer { restarted.detach() }
        restarted.attach(client: client, subscriptionID: "subscription")
        await restarted.refreshProxies()
        #expect(client.selectCalls == [.init(proxy: "b", group: "Auto")])

        original["Auto"] = group("Auto", type: "Selector")
        let changedClient = MockMihomoClient(proxies: ProxySnapshot(proxies: original))
        restarted.attach(client: changedClient, subscriptionID: "subscription")
        await restarted.refreshProxies()
        #expect(changedClient.selectCalls.isEmpty)
    }

    private func snapshot(fixed: String? = nil) -> ProxySnapshot {
        ProxySnapshot(proxies: [
            "GLOBAL": group("GLOBAL", type: "Selector"),
            "Proxy": group("Proxy", type: "Selector"),
            "Auto": group("Auto", type: "URLTest", fixed: fixed),
            "Balance": group("Balance", type: "LoadBalance"),
            "a": ProxyNode(name: "a", type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil),
            "b": ProxyNode(name: "b", type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil),
        ])
    }

    private func group(_ name: String, type: String, fixed: String? = nil) -> ProxyNode {
        ProxyNode(name: name, type: type, history: [], now: fixed ?? "a", all: ["a", "b"], fixed: fixed)
    }
}

@MainActor
private final class SelectionMemory {
    var values: [String: [String: ProxySelection]] = [:]

    func session() -> CoreSession {
        CoreSession(
            clock: TestClock(),
            loadSelections: { self.values[$0] ?? [:] },
            saveSelections: { self.values[$0] = $1 }
        )
    }
}

private final class SelectionGate: Sendable {
    let entered: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private let pending = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(
        initialState: nil)

    init() {
        (entered, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    func wait() async -> Result<Void, MihomoError> {
        await withCheckedContinuation { response in
            pending.withLock { $0 = response }
            continuation.yield()
        }
    }

    func finish() {
        pending.withLock { $0.take() }?.resume(returning: .success(()))
    }
}
