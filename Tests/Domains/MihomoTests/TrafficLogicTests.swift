import Foundation
import Mihomo
import Testing

@Suite struct TrafficRingBufferTests {
    @Test func emptyStateAndDefaultCapacity() {
        let buffer = TrafficRingBuffer()

        #expect(buffer.capacity == 72)
        #expect(buffer.count == 0)
        #expect(buffer.isEmpty)
        #expect(buffer.latest == .zero)
        #expect(buffer.samples.isEmpty)
    }

    @Test func wrapsAndOrdersOldestToNewest() {
        var buffer = TrafficRingBuffer(capacity: 3)

        buffer.append(TrafficSample(up: 1, down: 10, upTotal: 1, downTotal: 10))
        buffer.append(TrafficSample(up: 2, down: 20, upTotal: 3, downTotal: 30))
        #expect(buffer.count == 2)
        #expect(!buffer.isEmpty)
        #expect(buffer.samples.map(\.up) == [1, 2])
        #expect(buffer.latest.up == 2)

        buffer.append(TrafficSample(up: 3, down: 30, upTotal: 6, downTotal: 60))
        buffer.append(TrafficSample(up: 4, down: 40, upTotal: 10, downTotal: 100))
        buffer.append(TrafficSample(up: 5, down: 50, upTotal: 15, downTotal: 150))

        #expect(buffer.count == 3)
        #expect(buffer.samples.map(\.up) == [3, 4, 5])
        #expect(buffer.latest.up == 5)
    }

    @Test func resetClearsSamplesAndPreservesCapacity() {
        var buffer = TrafficRingBuffer(capacity: 4)
        buffer.append(TrafficSample(up: 10, down: 20, upTotal: 10, downTotal: 20))
        buffer.append(TrafficSample(up: 30, down: 40, upTotal: 40, downTotal: 60))

        buffer.reset()

        #expect(buffer.capacity == 4)
        #expect(buffer.count == 0)
        #expect(buffer.isEmpty)
        #expect(buffer.latest == .zero)
        #expect(buffer.samples.isEmpty)

        buffer.append(TrafficSample(up: 99, down: 100, upTotal: 99, downTotal: 100))
        #expect(buffer.count == 1)
        #expect(buffer.latest.up == 99)
        #expect(buffer.samples.map(\.up) == [99])
    }

    @Test func equalityIgnoresWrapOffset() {
        var wrapped = TrafficRingBuffer(capacity: 3)
        for index in 1...5 {
            wrapped.append(TrafficSample(up: index, down: index * 2, upTotal: index, downTotal: index * 2))
        }

        var unWrapped = TrafficRingBuffer(capacity: 3)
        for index in 3...5 {
            unWrapped.append(TrafficSample(up: index, down: index * 2, upTotal: index, downTotal: index * 2))
        }

        #expect(wrapped == unWrapped)
    }
}

@Suite struct TrafficScaleTests {
    @Test func clampsBelowFloorAndAboveCeiling() {
        #expect(TrafficScale.level(-100) == 0)
        #expect(TrafficScale.level(0) == 0)
        #expect(TrafficScale.level(2_000) == 0)
        #expect(TrafficScale.level(8_000_000) == 1)
        #expect(TrafficScale.level(100_000_000) == 1)
    }

    @Test func logMidpointMapsToHalfAndIncreasesMonotonically() {
        let midpointBytesPerSecond = pow(10.0, (TrafficScale.floor + TrafficScale.ceiling) / 2.0)
        let midpointLevel = TrafficScale.level(midpointBytesPerSecond)
        #expect(abs(midpointLevel - 0.5) < 1e-9)

        let speeds: [Double] = [2_000, 10_000, 50_000, 250_000, 1_500_000, 8_000_000]
        let levels = speeds.map(TrafficScale.level)
        for index in 1..<levels.count {
            #expect(levels[index] > levels[index - 1])
        }
    }
}

@Suite struct ExitTrafficTests {
    @Test func baselineDoesNotEmitSharesOrIdle() {
        var traffic = ExitTraffic()
        traffic.ingest(
            [makeConnection(id: "c1", exit: "Tokyo", upload: 10_000, download: 50_000)],
            elapsed: .seconds(1)
        )

        #expect(traffic.exits().isEmpty)
        #expect(traffic.current == .zero)
        #expect(!traffic.isIdle)
    }

    @Test func aggregatesSharesSkipsRejectAndHandlesCounterReset() {
        var traffic = ExitTraffic(window: 2, idleAfter: 3, quietBelow: 512)

        traffic.ingest(
            [
                makeConnection(id: "tokyo", exit: "Tokyo", upload: 100, download: 400),
                makeConnection(id: "direct", exit: "DIRECT", upload: 200, download: 300),
                makeConnection(id: "reject", exit: "REJECT", upload: 500, download: 500),
                makeConnection(id: "drop", exit: "REJECT-DROP", upload: 500, download: 500),
            ],
            elapsed: .seconds(1)
        )

        // Interval 1: Tokyo +1000 down, DIRECT +500 up, REJECT & REJECT-DROP ignored.
        traffic.ingest(
            [
                makeConnection(id: "tokyo", exit: "Tokyo", upload: 100, download: 1_400),
                makeConnection(id: "direct", exit: "DIRECT", upload: 700, download: 300),
                makeConnection(id: "reject", exit: "REJECT", upload: 5_000, download: 5_000),
                makeConnection(id: "drop", exit: "REJECT-DROP", upload: 5_000, download: 5_000),
            ],
            elapsed: .seconds(1)
        )

        let afterTick1 = traffic.exits()
        #expect(afterTick1.count == 2)
        #expect(afterTick1[0].name == "Tokyo")
        #expect(!afterTick1[0].isDirect)
        #expect(afterTick1[0].rate == TrafficRate(upload: 0, download: 1_000))
        #expect(abs(afterTick1[0].share - (1_000.0 / 1_500.0)) < 1e-9)
        #expect(afterTick1[1].name == "DIRECT")
        #expect(afterTick1[1].isDirect)
        #expect(afterTick1[1].rate == TrafficRate(upload: 500, download: 0))

        // Interval 2: "tokyo" ID reused with lower counters (upload 50, download 200) -> full delta counted.
        // Also new connection "singapore" opens with upload 0, download 500.
        traffic.ingest(
            [
                makeConnection(id: "tokyo", exit: "Tokyo", upload: 50, download: 200),
                makeConnection(id: "direct", exit: "DIRECT", upload: 700, download: 300),
                makeConnection(id: "singapore", exit: "Singapore", upload: 0, download: 500),
            ],
            elapsed: .seconds(1)
        )

        // Window=2: Tokyo=(0+50)/2=25 up, (1000+200)/2=600 down; total=625/s
        // DIRECT=(500+0)/2=250 up; Singapore=(0+500)/2=250 down -> tie broken by name ("DIRECT" < "Singapore")
        let afterTick2 = traffic.exits()
        #expect(afterTick2.map(\.name) == ["Tokyo", "DIRECT", "Singapore"])
        #expect(afterTick2[0].rate == TrafficRate(upload: 25, download: 600))
        #expect(afterTick2[1].rate == TrafficRate(upload: 250, download: 0))
        #expect(afterTick2[2].rate == TrafficRate(upload: 0, download: 250))

        // Interval 3 pushes Interval 1 out of window=2.
        traffic.ingest(
            [
                makeConnection(id: "tokyo", exit: "Tokyo", upload: 50, download: 200),
                makeConnection(id: "direct", exit: "DIRECT", upload: 700, download: 300),
                makeConnection(id: "singapore", exit: "Singapore", upload: 0, download: 500),
            ],
            elapsed: .seconds(1)
        )

        // Window=2 now has Interval 2 + Interval 3 (zeros): Tokyo=(300+200)/2=250, Singapore=500/2=250, DIRECT=0 excluded.
        let afterTick3 = traffic.exits()
        #expect(afterTick3.map(\.name) == ["Singapore", "Tokyo"])
    }

    @Test func idleTransitionsAfterQuietSnapshots() {
        var traffic = ExitTraffic(window: 5, idleAfter: 3, quietBelow: 512)
        let base = [makeConnection(id: "c1", exit: "DIRECT", upload: 0, download: 0)]
        traffic.ingest(base, elapsed: .seconds(1))

        traffic.ingest([makeConnection(id: "c1", exit: "DIRECT", upload: 100, download: 100)], elapsed: .seconds(1))
        #expect(!traffic.isIdle)
        traffic.ingest([makeConnection(id: "c1", exit: "DIRECT", upload: 200, download: 200)], elapsed: .seconds(1))
        #expect(!traffic.isIdle)
        traffic.ingest([makeConnection(id: "c1", exit: "DIRECT", upload: 250, download: 250)], elapsed: .seconds(1))
        #expect(traffic.isIdle)

        // A busy tick resets quiet count.
        traffic.ingest([makeConnection(id: "c1", exit: "DIRECT", upload: 250, download: 1_250)], elapsed: .seconds(1))
        #expect(!traffic.isIdle)
        #expect(traffic.quietSnapshots == 0)
    }

    @Test func zeroAndNegativeElapsedDoNotDiluteSharesOrIncrementQuietSnapshots() {
        var traffic = ExitTraffic(window: 5, idleAfter: 2, quietBelow: 512)

        // Baseline with zero elapsed establishes counters without appending an interval.
        traffic.ingest([makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 200)], elapsed: .zero)
        #expect(traffic.exits().isEmpty)
        #expect(traffic.quietSnapshots == 0)

        // Positive tick establishes 1000 B/s download on Tokyo.
        traffic.ingest(
            [makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 1_200)],
            elapsed: .seconds(1)
        )
        #expect(traffic.exits().count == 1)
        #expect(traffic.exits()[0].rate == TrafficRate(upload: 0, download: 1_000))
        #expect(traffic.current == TrafficRate(upload: 0, download: 1_000))
        #expect(traffic.quietSnapshots == 0)

        // Non-positive elapsed ticks must not append empty intervals, dilute rates, or bump quietSnapshots.
        traffic.ingest([makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 1_500)], elapsed: .zero)
        traffic.ingest(
            [makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 1_600)],
            elapsed: .milliseconds(-50)
        )
        #expect(traffic.exits()[0].rate == TrafficRate(upload: 0, download: 1_000))
        #expect(traffic.current == TrafficRate(upload: 0, download: 1_000))
        #expect(traffic.quietSnapshots == 0)
        #expect(!traffic.isIdle)

        // Next valid tick still measures the full delta since the last positive-elapsed snapshot.
        traffic.ingest(
            [makeConnection(id: "c1", exit: "Tokyo", upload: 100, download: 2_200)],
            elapsed: .seconds(1)
        )
        #expect(traffic.exits()[0].rate == TrafficRate(upload: 0, download: 1_000))
    }
}

@Suite struct ConnectionDeltaMergerTests {
    @Test func mergesStablyCalculatesDeltasAndRemovesClosedConnections() {
        var merger = ConnectionDeltaMerger()

        // Snapshot 1: baseline
        let s1 = ConnectionSnapshot(
            downloadTotal: 1_000,
            uploadTotal: 500,
            memory: 10_000_000,
            connections: [
                makeConnection(id: "a", exit: "Tokyo", upload: 100, download: 200),
                makeConnection(id: "b", exit: "DIRECT", upload: 400, download: 800),
                makeConnection(id: "r", exit: "REJECT", upload: 10, download: 20),
            ]
        )
        let summary1 = merger.merge(s1, elapsed: .seconds(1))
        #expect(summary1.activeCount == 3)
        #expect(summary1.connections.map(\.id) == ["a", "b", "r"])
        #expect(summary1.connections.allSatisfy { $0.uploadRate == 0 && $0.downloadRate == 0 })
        #expect(summary1.exitShares.isEmpty)
        #expect(summary1.memory == 10_000_000)

        // Snapshot 2: "b" disappears, "a" and "r" are reordered in payload, "c" is added, "r" reuses ID.
        let s2 = ConnectionSnapshot(
            downloadTotal: 2_500,
            uploadTotal: 1_100,
            memory: 12_000_000,
            connections: [
                makeConnection(id: "c", exit: "Singapore", upload: 200, download: 400),
                makeConnection(id: "r", exit: "REJECT", upload: 5, download: 10),
                makeConnection(id: "a", exit: "Tokyo", upload: 300, download: 1_200),
            ]
        )
        let summary2 = merger.merge(s2, elapsed: .seconds(1))
        // Existing ["a", "r"] preserve relative order, new ["c"] appended at end.
        #expect(summary2.connections.map(\.id) == ["a", "r", "c"])
        #expect(summary2.activeCount == 3)
        #expect(summary2.memory == 12_000_000)

        // "a" delta: up +200, down +1000
        #expect(summary2.connections[0].uploadRate == 200)
        #expect(summary2.connections[0].downloadRate == 1_000)
        // "r" counter decreased -> reused ID: full 5 up, 10 down
        #expect(summary2.connections[1].uploadRate == 5)
        #expect(summary2.connections[1].downloadRate == 10)
        // "c" new after baseline: full 200 up, 400 down
        #expect(summary2.connections[2].uploadRate == 200)
        #expect(summary2.connections[2].downloadRate == 400)

        // Exit shares ignore REJECT ("r") and include Tokyo (1200/1800) and Singapore (600/1800)
        #expect(summary2.exitShares.map(\.name) == ["Tokyo", "Singapore"])
        #expect(abs(summary2.exitShares[0].share - (1_200.0 / 1_800.0)) < 1e-9)
        #expect(abs(summary2.exitShares[1].share - (600.0 / 1_800.0)) < 1e-9)
    }

    @Test func resetEstablishesCleanBaselineOnNextSnapshot() {
        var merger = ConnectionDeltaMerger()
        _ = merger.merge(
            ConnectionSnapshot(
                downloadTotal: 1_000,
                uploadTotal: 200,
                memory: 1_000,
                connections: [makeConnection(id: "a", exit: "Tokyo", upload: 200, download: 1_000)]
            ),
            elapsed: .seconds(1)
        )
        let preReset = merger.merge(
            ConnectionSnapshot(
                downloadTotal: 2_000,
                uploadTotal: 400,
                memory: 1_000,
                connections: [makeConnection(id: "a", exit: "Tokyo", upload: 400, download: 2_000)]
            ),
            elapsed: .seconds(1)
        )
        #expect(preReset.connections[0].uploadRate == 200)
        #expect(!preReset.exitShares.isEmpty)

        merger.reset()
        #expect(merger.connections.isEmpty)

        let postReset = merger.merge(
            ConnectionSnapshot(
                downloadTotal: 50_000,
                uploadTotal: 10_000,
                memory: 2_000,
                connections: [makeConnection(id: "b", exit: "Tokyo", upload: 10_000, download: 50_000)]
            ),
            elapsed: .seconds(1)
        )
        #expect(postReset.connections.count == 1)
        #expect(postReset.connections[0].uploadRate == 0)
        #expect(postReset.connections[0].downloadRate == 0)
        #expect(postReset.exitShares.isEmpty)
    }
}

private func makeConnection(id: String, exit: String, upload: Int, download: Int) -> Connection {
    Connection(
        id: id,
        upload: upload,
        download: download,
        start: "2026-12-06T11:23:39.302054-08:00",
        chains: [exit, "Select"],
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
