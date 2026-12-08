import Foundation
import Mihomo
import Observation
import Testing
import os

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CoreSessionTests {
    @Test func zeroStreamsRunUntilDemandedAndRefCountsMultipleConsumers() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }
        var events = streams.lifecycleEvents.makeAsyncIterator()

        session.attach(client: client, streams: streams)
        await Task.yield()

        #expect(session.isAttached)
        #expect(session.streamHealth == .inactive)
        #expect(streams.trafficOpenCount == 0)
        #expect(streams.connectionsOpenCount == 0)
        #expect(streams.logsOpenCount == 0)

        // First consumer demands traffic -> opens traffic stream.
        session.setDemands([.traffic], for: "menubar")
        #expect(await events.next() == .openedTraffic)
        #expect(streams.trafficOpenCount == 1)
        #expect(streams.activeTrafficCount == 1)
        #expect(session.trafficHealth == .connecting)
        #expect(session.streamHealth == .connecting)

        // Second consumer demands traffic + connections -> traffic is shared, connections opens.
        session.setDemands([.traffic, .connections], for: "mainwindow")
        #expect(await events.next() == .openedConnections(.seconds(1)))
        #expect(streams.trafficOpenCount == 1)
        #expect(streams.connectionsOpenCount == 1)
        #expect(streams.activeTrafficCount == 1)
        #expect(streams.activeConnectionsCount == 1)

        // First consumer clears -> traffic remains open because mainwindow still demands it.
        session.clearDemands(for: "menubar")
        await Task.yield()
        #expect(streams.activeTrafficCount == 1)
        #expect(streams.trafficCloseCount == 0)

        // Second consumer clears -> both streams close immediately and health becomes inactive.
        session.clearDemands(for: "mainwindow")
        let closed1 = try #require(await events.next())
        let closed2 = try #require(await events.next())
        #expect(Set([closed1, closed2]) == [.closedTraffic, .closedConnections])
        #expect(streams.activeTrafficCount == 0)
        #expect(streams.activeConnectionsCount == 0)
        #expect(session.trafficHealth == .inactive)
        #expect(session.connectionsHealth == .inactive)
        #expect(session.streamHealth == .inactive)
    }

    @Test func trafficAndConnectionStreamsUpdateSessionState() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }
        var events = streams.lifecycleEvents.makeAsyncIterator()

        session.attach(client: client, streams: streams)
        session.setDemands([.traffic, .connections], for: "panel")
        _ = await events.next()
        _ = await events.next()

        let sample = TrafficSample(up: 1_200, down: 45_000, upTotal: 1_200, downTotal: 45_000)
        streams.sendTraffic(sample)
        await waitUntil(session) { $0.currentTraffic == sample }

        #expect(session.trafficHealth == .live)
        #expect(session.connectionsHealth == .connecting)
        #expect(session.streamHealth == .connecting)
        #expect(session.trafficHistory.count == 1)
        #expect(session.trafficHistory.latest == sample)

        let baseSnapshot = ConnectionSnapshot(
            downloadTotal: 1_000,
            uploadTotal: 200,
            memory: 24_000_000,
            connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 200, download: 1_000)]
        )
        streams.sendConnections(baseSnapshot)
        await waitUntil(session) { $0.activeConnectionCount == 1 && $0.coreMemoryBytes == 24_000_000 }
        #expect(session.connectionsHealth == .live)
        #expect(session.streamHealth == .live)

        let nextSnapshot = ConnectionSnapshot(
            downloadTotal: 5_000,
            uploadTotal: 600,
            memory: 25_000_000,
            connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 600, download: 5_000)]
        )
        streams.sendConnections(nextSnapshot)
        await waitUntil(session) { $0.coreMemoryBytes == 25_000_000 }

        #expect(session.connections.count == 1)
        #expect(session.connections[0].uploadRate == 400)
        #expect(session.connections[0].downloadRate == 4_000)
        #expect(session.exitShares.map(\.name) == ["Tokyo"])
        #expect(!session.isTrafficIdle)
    }

    @Test func logsDemandOpensAndCollectsMessages() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }
        var events = streams.lifecycleEvents.makeAsyncIterator()

        session.attach(client: client, streams: streams)
        session.setDemands([.logs(.info)], for: "logs")
        #expect(await events.next() == .openedLogs(.info))
        // Logs alone should not arm a 1-second stall timer.
        await Task.yield()

        streams.sendLog(LogMessage(type: "info", payload: "matched DIRECT"))
        await waitUntil(session) { $0.logs.count == 1 }
        #expect(session.logs.first?.payload == "matched DIRECT")
        #expect(session.logsHealth == .live)
        #expect(session.streamHealth == .live)

        session.clearDemands(for: "logs")
        #expect(await events.next() == .closedLogs(.info))
        #expect(session.logsHealth == .inactive)
        #expect(session.streamHealth == .inactive)
    }

    @Test func detachClearsLiveStateAndPreventsStaleSessionWrites() async throws {
        let clock = TestClock()
        let oldStreams = MockMihomoStreams()
        var oldEvents = oldStreams.lifecycleEvents.makeAsyncIterator()

        let oldRefreshGate = OSAllocatedUnfairLock<CheckedContinuation<Result<ProxySnapshot, MihomoError>, Never>?>(
            initialState: nil)
        let (enteredStream, enteredContinuation) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        var enteredIterator = enteredStream.makeAsyncIterator()

        let oldSnapshot = ProxySnapshot(proxies: [
            "OldGroup": makeGroup(name: "OldGroup", type: "Selector", all: ["OldNode"], now: "OldNode"),
            "OldNode": makeProxy(name: "OldNode"),
        ])
        let oldClient = MockMihomoClient(proxiesHandler: {
            await withCheckedContinuation { continuation in
                oldRefreshGate.withLock { $0 = continuation }
                enteredContinuation.yield()
            }
        })

        let session = CoreSession(clock: clock)
        defer { session.detach() }
        session.setDemands([.traffic], for: "menubar")
        session.attach(client: oldClient, streams: oldStreams)
        #expect(await oldEvents.next() == .openedTraffic)

        // Wait via async gate signal until oldClient.proxies() is suspended in flight.
        _ = await enteredIterator.next()

        // Send a live traffic sample on old session, then detach.
        oldStreams.sendTraffic(TrafficSample(up: 100, down: 200, upTotal: 100, downTotal: 200))
        await waitUntil(session) { $0.currentTraffic.up == 100 }

        session.detach()
        #expect(await oldEvents.next() == .closedTraffic)
        #expect(!session.isAttached)
        #expect(session.streamHealth == .inactive)
        #expect(session.trafficHealth == .inactive)
        #expect(session.currentTraffic == .zero)
        #expect(session.trafficHistory.isEmpty)
        #expect(session.connections.isEmpty)
        #expect(session.exitShares.isEmpty)
        #expect(session.proxies == nil)
        #expect(session.proxyGroups.isEmpty)
        #expect(session.nodesByName.isEmpty)

        // Resume old refresh after detach; generation guard must drop the stale snapshot.
        oldRefreshGate.withLock { $0.take() }?.resume(returning: .success(oldSnapshot))
        await Task.yield()
        #expect(session.proxies == nil)
        #expect(session.proxyGroups.isEmpty)

        // Re-attaching with new streams automatically restarts preserved consumer demands.
        let newStreams = MockMihomoStreams()
        var newEvents = newStreams.lifecycleEvents.makeAsyncIterator()
        let newSnapshot = ProxySnapshot(proxies: [
            "NewGroup": makeGroup(name: "NewGroup", type: "Selector", all: ["NewNode"], now: "NewNode"),
            "NewNode": makeProxy(name: "NewNode"),
        ])
        let newClient = MockMihomoClient(proxies: newSnapshot)
        session.attach(client: newClient, streams: newStreams)

        #expect(await newEvents.next() == .openedTraffic)
        await waitUntil(session) { $0.proxies == newSnapshot }
        #expect(session.proxyGroups.map(\.name) == ["NewGroup"])
    }

    @Test func stallDetectionTransitionsWithTestClock() async throws {
        let clock = TestClock()
        var sleeps = clock.sleeps.makeAsyncIterator()
        let streams = MockMihomoStreams()
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock, stallTimeout: .seconds(5))
        defer { session.detach() }

        session.attach(client: client, streams: streams)
        session.setDemands([.traffic], for: "menubar")
        #expect(await events.next() == .openedTraffic)

        let firstSleep = try #require(await sleeps.next())
        #expect(firstSleep.duration == .seconds(5))
        firstSleep.end()

        await waitUntil(session) { $0.streamHealth == .stalled }
        #expect(session.trafficHealth == .stalled)

        // A new message recovers health back to .live and arms a fresh 5s sleep.
        streams.sendTraffic(TrafficSample(up: 50, down: 100, upTotal: 50, downTotal: 100))
        await waitUntil(session) { $0.streamHealth == .live }

        let secondSleep = try #require(await sleeps.next())
        #expect(secondSleep.duration == .seconds(5))

        // A disconnect transitions to .disconnected and cancels the stall watchdog.
        streams.failTraffic(.unreachable("socket reset"))
        await waitUntil(session) {
            if case .disconnected(.unreachable("socket reset")) = $0.streamHealth { return true }
            return false
        }
        secondSleep.end()
        await Task.yield()
        #expect(session.streamHealth == .disconnected(.unreachable("socket reset")))
    }

    @Test func perStreamHealthAndIndependentStallWatchdogs() async throws {
        let clock = TestClock()
        var sleeps = clock.sleeps.makeAsyncIterator()
        let streams = MockMihomoStreams()
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock, stallTimeout: .seconds(5))
        defer { session.detach() }

        session.attach(client: client, streams: streams)

        // Arm traffic first so we know its sleep instance cleanly.
        session.setDemands([.traffic], for: "menubar")
        #expect(await events.next() == .openedTraffic)
        _ = try #require(await sleeps.next())
        streams.sendTraffic(TrafficSample(up: 10, down: 20, upTotal: 10, downTotal: 20))
        await waitUntil(session) { $0.trafficHealth == .live }
        let trafficWatchdog = try #require(await sleeps.next())

        // Now add connections demand; its watchdog is independent.
        session.setDemands([.traffic, .connections], for: "panel")
        #expect(await events.next() == .openedConnections(.seconds(1)))
        _ = try #require(await sleeps.next())
        streams.sendConnections(
            ConnectionSnapshot(downloadTotal: 100, uploadTotal: 50, memory: 1_000, connections: []))
        await waitUntil(session) { $0.connectionsHealth == .live }
        let connectionsWatchdog = try #require(await sleeps.next())
        #expect(session.streamHealth == .live)

        // Traffic stalls while connections keeps ticking -> aggregate must stay .stalled.
        trafficWatchdog.end()
        await waitUntil(session) { $0.trafficHealth == .stalled }
        #expect(session.streamHealth == .stalled)

        streams.sendConnections(
            ConnectionSnapshot(downloadTotal: 200, uploadTotal: 100, memory: 2_000, connections: []))
        await waitUntil(session) { $0.coreMemoryBytes == 2_000 }
        _ = try #require(await sleeps.next())
        #expect(session.trafficHealth == .stalled)
        #expect(session.connectionsHealth == .live)
        #expect(session.streamHealth == .stalled)

        // Traffic fails with .unauthorized while connections keeps ticking -> aggregate must stay .failed(.unauthorized).
        streams.failTraffic(.unauthorized)
        await waitUntil(session) { $0.trafficHealth == .failed(.unauthorized) }
        #expect(session.streamHealth == .failed(.unauthorized))

        streams.sendConnections(
            ConnectionSnapshot(downloadTotal: 300, uploadTotal: 150, memory: 3_000, connections: []))
        await waitUntil(session) { $0.coreMemoryBytes == 3_000 }
        _ = try #require(await sleeps.next())
        #expect(session.connectionsHealth == .live)
        #expect(session.streamHealth == .failed(.unauthorized))

        // Clearing traffic demand resets trafficHealth to .inactive and restores aggregate to .live.
        session.clearDemands(for: "menubar")
        session.setDemands([.connections], for: "panel")
        #expect(await events.next() == .closedTraffic)
        #expect(session.trafficHealth == .inactive)
        #expect(session.streamHealth == .live)
        connectionsWatchdog.end()
    }

    @Test func singleLogsStreamAtBroadestDemandedLevelWithZeroDuplicates() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        session.attach(client: client, streams: streams)

        // Consumer 1 demands .info -> opens one .info stream.
        session.setDemands([.logs(.info)], for: "panel")
        #expect(await events.next() == .openedLogs(.info))
        #expect(streams.logsOpenCount == 1)
        #expect(streams.activeLogCount == 1)

        // Consumer 2 demands narrower .warning -> keeps the existing .info stream without reopening.
        session.setDemands([.logs(.warning)], for: "badge")
        await Task.yield()
        #expect(streams.logsOpenCount == 1)
        #expect(streams.activeLogCount == 1)

        // Debug messages are filtered out while subscribed at .info; warning passes through once.
        streams.sendLog(LogMessage(type: "debug", payload: "hidden debug"))
        streams.sendLog(LogMessage(type: "warning", payload: "visible warning"))
        await waitUntil(session) { $0.logs.count == 1 }
        #expect(session.logs.map(\.payload) == ["visible warning"])

        // Consumer 3 demands broader .debug -> replaces .info with ONE .debug stream.
        session.setDemands([.logs(.debug)], for: "inspector")
        #expect(await events.next() == .closedLogs(.info))
        #expect(await events.next() == .openedLogs(.debug))
        #expect(streams.logsOpenCount == 2)
        #expect(streams.activeLogCount == 1)

        streams.sendLog(LogMessage(type: "debug", payload: "now visible debug"))
        streams.sendLog(LogMessage(type: "error", payload: "visible error"))
        await waitUntil(session) { $0.logs.count == 3 }
        #expect(session.logs.map(\.payload) == ["visible warning", "now visible debug", "visible error"])
    }

    @Test func mockStreamsSendLogHonorsSubscribedLevelAndAbove() async throws {
        func collect(level: LogMessage.Level) async throws -> [String] {
            let streams = MockMihomoStreams()
            var events = streams.lifecycleEvents.makeAsyncIterator()
            var iterator = streams.logs(level: level).makeAsyncIterator()
            let collector = Task { () -> [String] in
                var payloads: [String] = []
                while let event = try await iterator.next() {
                    if case .message(let msg) = event {
                        payloads.append(msg.payload)
                        if msg.payload == "sentinel-error" { break }
                    }
                }
                return payloads
            }
            defer { collector.cancel() }
            #expect(await events.next() == .openedLogs(level))
            streams.sendLog(LogMessage(type: "debug", payload: "d"))
            streams.sendLog(LogMessage(type: "info", payload: "i"))
            streams.sendLog(LogMessage(type: "warning", payload: "w"))
            streams.sendLog(LogMessage(type: "error", payload: "sentinel-error"))
            return try await collector.value
        }

        #expect(try await collect(level: .debug) == ["d", "i", "w", "sentinel-error"])
        #expect(try await collect(level: .info) == ["i", "w", "sentinel-error"])
        #expect(try await collect(level: .warning) == ["w", "sentinel-error"])
        #expect(try await collect(level: .error) == ["sentinel-error"])
    }

    @Test func detachDuringInFlightDelayAndGroupDelayThrowsCancelled() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let delayGate = OSAllocatedUnfairLock<CheckedContinuation<Result<ProxyDelay, MihomoError>, Never>?>(
            initialState: nil)
        let groupDelayGate = OSAllocatedUnfairLock<CheckedContinuation<Result<GroupDelays, MihomoError>, Never>?>(
            initialState: nil)
        let (delayEntered, delayEnteredCont) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (groupEntered, groupEnteredCont) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))

        let client = MockMihomoClient(
            delayHandler: { _, _, _ in
                await withCheckedContinuation { continuation in
                    delayGate.withLock { $0 = continuation }
                    delayEnteredCont.yield()
                }
            },
            groupDelayHandler: { _, _, _ in
                await withCheckedContinuation { continuation in
                    groupDelayGate.withLock { $0 = continuation }
                    groupEnteredCont.yield()
                }
            }
        )
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        // Test testDelay cancelled by detach.
        session.attach(client: client, streams: streams)
        let delayTask = Task {
            try await session.testDelay(of: "node-a", url: "http://127.0.0.1/generate_204", timeout: .seconds(5))
        }
        var delayIter = delayEntered.makeAsyncIterator()
        _ = await delayIter.next()
        session.detach()
        delayGate.withLock { $0.take() }?.resume(returning: .success(ProxyDelay(delay: 25)))
        await #expect(throws: MihomoError.cancelled) {
            _ = try await delayTask.value
        }

        // Test testGroupDelay cancelled by detach.
        session.attach(client: client, streams: streams)
        let groupDelayTask = Task {
            try await session.testGroupDelay(of: "Proxy", url: "http://127.0.0.1/generate_204", timeout: .seconds(5))
        }
        var groupIter = groupEntered.makeAsyncIterator()
        _ = await groupIter.next()
        session.detach()
        groupDelayGate.withLock { $0.take() }?.resume(returning: .success(["node-a": 25]))
        await #expect(throws: MihomoError.cancelled) {
            _ = try await groupDelayTask.value
        }
    }

    @Test func staleStreamEventsAfterClearDemandsDoNotResurrectState() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        session.attach(client: client, streams: streams)
        session.setDemands([.traffic, .connections, .logs(.info)], for: "panel")
        _ = await events.next()
        _ = await events.next()
        _ = await events.next()

        let initialTraffic = TrafficSample(up: 10, down: 20, upTotal: 10, downTotal: 20)
        streams.sendTraffic(initialTraffic)
        await waitUntil(session) { $0.currentTraffic == initialTraffic }

        // Emit events and failures right before clearing demands synchronously on @MainActor.
        let staleTraffic = TrafficSample(up: 9_999, down: 9_999, upTotal: 9_999, downTotal: 9_999)
        streams.sendTraffic(staleTraffic)
        streams.failTraffic(.unauthorized)
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 1_000,
                uploadTotal: 500,
                memory: 88_888_888,
                connections: [makeConnection(id: "stale", exit: "Tokyo", upload: 500, download: 1_000)]
            ))
        streams.sendLog(LogMessage(type: "info", payload: "stale log"))
        session.clearDemands(for: "panel")

        // Drain the 3 close events so the background stream tasks have fully unwound.
        _ = await events.next()
        _ = await events.next()
        _ = await events.next()
        await Task.yield()

        #expect(session.streamHealth == .inactive)
        #expect(session.trafficHealth == .inactive)
        #expect(session.connectionsHealth == .inactive)
        #expect(session.logsHealth == .inactive)
        #expect(session.currentTraffic == initialTraffic)
        #expect(session.coreMemoryBytes == 0)
        #expect(session.connections.isEmpty)
        #expect(session.logs.isEmpty)
    }

    @Test func connectionsReconnectResetsMergerBaseline() async throws {
        let clock = TestClock()
        var sleeps = clock.sleeps.makeAsyncIterator()
        let streams = MockMihomoStreams(clock: clock)
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock, stallTimeout: .seconds(5))
        defer { session.detach() }

        session.attach(client: client, streams: streams)
        session.setDemands([.connections], for: "panel")
        #expect(await events.next() == .openedConnections(.seconds(1)))
        _ = try #require(await sleeps.next())  // connections stall watchdog

        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 1_000,
                uploadTotal: 100,
                memory: 10_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 1_000)]
            ))
        await waitUntil(session) { $0.activeConnectionCount == 1 }
        _ = try #require(await sleeps.next())  // re-armed stall watchdog

        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 3_000,
                uploadTotal: 300,
                memory: 12_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 300, download: 3_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 12_000 }
        #expect(session.connections.first?.uploadRate == 200)
        _ = try #require(await sleeps.next())  // re-armed stall watchdog

        // Simulate WebSocket disconnect -> MihomoStream arms reconnect backoff sleep.
        streams.failConnections(.unreachable("socket reset"))
        #expect(await events.next() == .closedConnections)
        await waitUntil(session) { $0.connectionsHealth == .disconnected(.unreachable("socket reset")) }
        let reconnectSleep = try #require(await sleeps.next())
        reconnectSleep.end()
        #expect(await events.next() == .openedConnections(.seconds(1)))

        // First snapshot after reconnect carries large cumulative counters -> must establish a clean 0-rate baseline.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 500_000,
                uploadTotal: 50_000,
                memory: 20_000,
                connections: [makeConnection(id: "c2", exit: "Tokyo", upload: 50_000, download: 500_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 20_000 }
        #expect(session.connectionsHealth == .live)
        #expect(session.connections.map(\.id) == ["c2"])
        #expect(session.connections.first?.uploadRate == 0)
        #expect(session.connections.first?.downloadRate == 0)
        #expect(session.exitShares.isEmpty)

        // Second snapshot after reconnect calculates delta cleanly from the new baseline.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 501_000,
                uploadTotal: 50_200,
                memory: 21_000,
                connections: [makeConnection(id: "c2", exit: "Tokyo", upload: 50_200, download: 501_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 21_000 }
        #expect(session.connections.first?.uploadRate == 200)
        #expect(session.connections.first?.downloadRate == 1_000)
        #expect(session.exitShares.map(\.name) == ["Tokyo"])
    }

    @Test func terminalStreamErrorTransitionsToFailed() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        var events = streams.lifecycleEvents.makeAsyncIterator()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        session.attach(client: client, streams: streams)
        session.setDemands([.traffic], for: "menubar")
        _ = await events.next()

        streams.failTraffic(.unauthorized)
        await waitUntil(session) { $0.streamHealth == .failed(.unauthorized) }
        #expect(session.trafficHealth == .failed(.unauthorized))
    }

    @Test func clampsNonPositiveHistoryCapacity() {
        let session = CoreSession(clock: TestClock(), historyCapacity: 0)
        #expect(session.trafficHistory.capacity == 1)
    }

    @Test func proxyGroupsPreserveGlobalOrderAndSelectRefreshes() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()

        let initial = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup(
                name: "GLOBAL",
                type: "Selector",
                all: ["DIRECT", "REJECT", "Proxy", "Auto", "Fallback", "node-a", "node-b"],
                now: "Proxy"
            ),
            "Auto": makeGroup(name: "Auto", type: "URLTest", all: ["node-a", "node-b"], now: "node-a"),
            "Proxy": makeGroup(name: "Proxy", type: "Selector", all: ["Auto", "node-a", "node-b"], now: "Auto"),
            "Fallback": makeGroup(name: "Fallback", type: "Fallback", all: ["node-a", "node-b"], now: "node-a"),
            "Extra": makeGroup(name: "Extra", type: "LoadBalance", all: ["node-a", "node-b"], now: nil),
            "node-a": makeProxy(name: "node-a"),
            "node-b": makeProxy(name: "node-b"),
            "DIRECT": makeProxy(name: "DIRECT", type: "Direct"),
        ])

        let updated = ProxySnapshot(proxies: [
            "GLOBAL": makeGroup(
                name: "GLOBAL",
                type: "Selector",
                all: ["DIRECT", "REJECT", "Proxy", "Auto", "Fallback", "node-a", "node-b"],
                now: "Proxy"
            ),
            "Auto": makeGroup(name: "Auto", type: "URLTest", all: ["node-a", "node-b"], now: "node-a"),
            "Proxy": makeGroup(name: "Proxy", type: "Selector", all: ["Auto", "node-a", "node-b"], now: "node-b"),
            "Fallback": makeGroup(name: "Fallback", type: "Fallback", all: ["node-a", "node-b"], now: "node-a"),
            "Extra": makeGroup(name: "Extra", type: "LoadBalance", all: ["node-a", "node-b"], now: nil),
            "node-a": makeProxy(name: "node-a"),
            "node-b": makeProxy(name: "node-b"),
            "DIRECT": makeProxy(name: "DIRECT", type: "Direct"),
        ])

        let client = MockMihomoClient(
            proxies: initial,
            delayResult: ProxyDelay(delay: 42),
            groupDelayResult: ["node-a": 42, "node-b": 99]
        )
        client.selectHandler = { _, _ in
            client.proxiesResult = updated
            return .success(())
        }

        let session = CoreSession(clock: clock)
        defer { session.detach() }
        session.attach(client: client, streams: streams)
        await waitUntil(session) { $0.proxies == initial }

        // GLOBAL excluded from proxyGroups, kept in nodesByName; GLOBAL.all order preserved; Extra sorted at end.
        #expect(session.proxyGroups.map(\.name) == ["Proxy", "Auto", "Fallback", "Extra"])
        #expect(session.nodesByName["GLOBAL"] != nil)
        #expect(session.nodesByName["Proxy"]?.now == "Auto")

        try await session.select("node-b", in: "Proxy")
        #expect(client.selectCalls == [MockMihomoClient.SelectCall(proxy: "node-b", group: "Proxy")])
        #expect(session.nodesByName["Proxy"]?.now == "node-b")
        #expect(session.proxyGroups.first?.now == "node-b")

        let delay = try await session.testDelay(
            of: "node-a", url: "http://127.0.0.1/generate_204", timeout: .seconds(5))
        #expect(delay == ProxyDelay(delay: 42))

        let groupDelay = try await session.testGroupDelay(
            of: "Auto", url: "http://127.0.0.1/generate_204", timeout: .seconds(5))
        #expect(groupDelay == ["node-a": 42, "node-b": 99])
    }

    @Test func unpinClearsFixedSelectionAndCancelsOnDetach() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()

        let pinnedSnapshot = ProxySnapshot(proxies: [
            "Auto": ProxyNode(
                name: "Auto", type: "URLTest", history: [], now: "node-b", all: ["node-a", "node-b"], fixed: "node-b"),
            "node-a": makeProxy(name: "node-a"),
            "node-b": makeProxy(name: "node-b"),
        ])
        let unpinnedSnapshot = ProxySnapshot(proxies: [
            "Auto": ProxyNode(
                name: "Auto", type: "URLTest", history: [], now: "node-a", all: ["node-a", "node-b"], fixed: nil),
            "node-a": makeProxy(name: "node-a"),
            "node-b": makeProxy(name: "node-b"),
        ])

        let client = MockMihomoClient(proxies: pinnedSnapshot)
        client.unpinHandler = { _ in
            client.proxiesResult = unpinnedSnapshot
            return .success(())
        }

        let session = CoreSession(clock: clock)
        defer { session.detach() }
        session.attach(client: client, streams: streams)
        await waitUntil(session) { $0.proxies == pinnedSnapshot }
        #expect(session.nodesByName["Auto"]?.fixed == "node-b")

        try await session.unpin(group: "Auto")
        #expect(client.unpinCalls == ["Auto"])
        #expect(session.nodesByName["Auto"]?.fixed == nil)
        #expect(session.nodesByName["Auto"]?.now == "node-a")

        // Detaching while unpin is in flight throws .cancelled.
        let gate = OSAllocatedUnfairLock<CheckedContinuation<Result<Void, MihomoError>, Never>?>(initialState: nil)
        let (entered, enteredCont) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        client.unpinHandler = { _ in
            await withCheckedContinuation { continuation in
                gate.withLock { $0 = continuation }
                enteredCont.yield()
            }
        }
        let unpinTask = Task {
            try await session.unpin(group: "Auto")
        }
        var iter = entered.makeAsyncIterator()
        _ = await iter.next()
        session.detach()
        gate.withLock { $0.take() }?.resume(returning: .success(()))
        await #expect(throws: MihomoError.cancelled) {
            try await unpinTask.value
        }
    }

    @Test func proxyGroupsSortAlphabeticallyWithoutGlobal() async {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let snapshot = ProxySnapshot(proxies: [
            "Zeta": makeGroup(name: "Zeta", type: "Selector", all: ["n1"], now: "n1"),
            "Alpha": makeGroup(name: "Alpha", type: "URLTest", all: ["n1"], now: "n1"),
            "n1": makeProxy(name: "n1"),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        session.attach(client: client, streams: streams)
        await waitUntil(session) { $0.proxies == snapshot }

        #expect(session.proxyGroups.map(\.name) == ["Alpha", "Zeta"])
    }

    @Test func reconnectStreamsNoOpsWhenDetachedOrWithoutDemands() async {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let client = MockMihomoClient()
        let session = CoreSession(clock: clock)
        defer { session.detach() }

        // Detached: safe no-op.
        session.reconnectStreams()
        #expect(!session.isAttached)
        #expect(streams.trafficOpenCount == 0)

        // Attached with empty demands: safe no-op.
        session.attach(client: client, streams: streams)
        session.reconnectStreams()
        await Task.yield()
        #expect(streams.trafficOpenCount == 0)
        #expect(streams.connectionsOpenCount == 0)
        #expect(streams.logsOpenCount == 0)
        #expect(session.streamHealth == .inactive)
    }

    @Test func reconnectStreamsRestartsDemandedStreamsPreservesStateAndResetsConnectionBaseline() async throws {
        let clock = TestClock()
        let streams = MockMihomoStreams()
        let snapshot = ProxySnapshot(proxies: [
            "Proxy": makeGroup(name: "Proxy", type: "Selector", all: ["Tokyo"], now: "Tokyo"),
            "Tokyo": makeProxy(name: "Tokyo"),
        ])
        let client = MockMihomoClient(proxies: snapshot)
        let session = CoreSession(clock: clock)
        defer { session.detach() }
        var events = streams.lifecycleEvents.makeAsyncIterator()

        session.attach(client: client, streams: streams)
        session.setDemands([.traffic, .connections, .logs(.info)], for: "panel")
        await waitUntil(session) { $0.proxies == snapshot }
        _ = await events.next()
        _ = await events.next()
        _ = await events.next()

        // Establish a non-zero connection rate before reconnecting.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 1_000,
                uploadTotal: 200,
                memory: 10_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 200, download: 1_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 10_000 }
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 5_000,
                uploadTotal: 600,
                memory: 12_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 600, download: 5_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 12_000 }
        #expect(session.connections.first?.uploadRate == 400)
        #expect(session.connections.first?.downloadRate == 4_000)

        // Reconnect: drops old streams, opens fresh ones, keeps demands and proxies.
        session.reconnectStreams()
        #expect(session.isAttached)
        #expect(session.activeDemands == [.traffic, .connections, .logs(.info)])
        #expect(session.proxies == snapshot)
        #expect(session.trafficHealth == .connecting)
        #expect(session.connectionsHealth == .connecting)
        #expect(session.logsHealth == .connecting)

        while streams.trafficOpenCount < 2 || streams.connectionsOpenCount < 2 || streams.logsOpenCount < 2
            || streams.trafficCloseCount < 1 || streams.connectionsCloseCount < 1 || streams.logsCloseCount < 1
        {
            await Task.yield()
        }
        #expect(streams.activeTrafficCount == 1)
        #expect(streams.activeConnectionsCount == 1)
        #expect(streams.activeLogCount == 1)

        // First post-reconnect snapshot re-establishes ConnectionDeltaMerger baseline with 0 rates.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 9_000,
                uploadTotal: 1_000,
                memory: 14_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 1_000, download: 9_000)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 14_000 }
        #expect(session.connections.first?.uploadRate == 0)
        #expect(session.connections.first?.downloadRate == 0)
        #expect(session.connectionsHealth == .live)

        // Second post-reconnect snapshot computes clean delta rates from the new baseline.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 10_500,
                uploadTotal: 1_250,
                memory: 15_000,
                connections: [makeConnection(id: "c1", exit: "Tokyo", upload: 1_250, download: 10_500)]
            ))
        await waitUntil(session) { $0.coreMemoryBytes == 15_000 }
        #expect(session.connections.first?.uploadRate == 250)
        #expect(session.connections.first?.downloadRate == 1_500)

        streams.sendTraffic(TrafficSample(up: 10, down: 20, upTotal: 10, downTotal: 20))
        streams.sendLog(LogMessage(type: "info", payload: "reconnected"))
        await waitUntil(session) { $0.trafficHealth == .live && $0.logsHealth == .live }
        #expect(session.streamHealth == .live)
    }

    private func waitUntil(_ session: CoreSession, matches predicate: (CoreSession) -> Bool) async {
        while !predicate(session) {
            await withCheckedContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                withObservationTracking {
                    _ = session.isAttached
                    _ = session.streamHealth
                    _ = session.trafficHealth
                    _ = session.connectionsHealth
                    _ = session.logsHealth
                    _ = session.proxies
                    _ = session.proxyGroups
                    _ = session.currentTraffic
                    _ = session.activeConnectionCount
                    _ = session.exitShares
                    _ = session.coreMemoryBytes
                    _ = session.logs
                } onChange: {
                    if resumed.withLock({
                        let shouldResume = !$0
                        $0 = true
                        return shouldResume
                    }) {
                        continuation.resume()
                    }
                }
                if predicate(session),
                    resumed.withLock({
                        let shouldResume = !$0
                        $0 = true
                        return shouldResume
                    })
                {
                    continuation.resume()
                }
            }
        }
    }
}

private func makeGroup(name: String, type: String, all: [String], now: String?) -> ProxyNode {
    ProxyNode(name: name, type: type, history: [], now: now, all: all, fixed: nil)
}

private func makeProxy(name: String, type: String = "Shadowsocks") -> ProxyNode {
    ProxyNode(name: name, type: type, history: [], now: nil, all: nil, fixed: nil)
}

private func makeConnection(id: String, exit: String, upload: Int, download: Int) -> Connection {
    Connection(
        id: id,
        upload: upload,
        download: download,
        start: "2026-12-06T11:23:39.302054-08:00",
        chains: [exit, "Proxy"],
        rule: "MATCH",
        rulePayload: "",
        metadata: ConnectionMetadata(
            network: "tcp",
            type: "HTTPS",
            sourceIP: "127.0.0.1",
            sourcePort: "50000",
            destinationIP: "1.1.1.1",
            destinationPort: "443",
            host: "example.com",
            process: "curl",
            processPath: "/usr/bin/curl"
        )
    )
}
