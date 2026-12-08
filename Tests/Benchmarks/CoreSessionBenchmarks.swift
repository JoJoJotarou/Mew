import Foundation
import Mihomo
import Testing

@Suite(.enabled(if: ProcessInfo.processInfo.environment["MEW_BENCH"] == "1", "run via make bench"))
@MainActor
struct CoreSessionBenchmarks {
    @Test func proxySnapshotIngestion2000Nodes() async {
        let snapshot = SyntheticData.proxySnapshot(nodeCount: 2_000, groupCount: 20)
        let client = MockMihomoClient(proxies: snapshot)
        let streams = MockMihomoStreams()
        let session = CoreSession(clock: PassiveClock())
        session.attach(client: client, streams: streams)
        await session.refreshProxies()

        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(20)
        for _ in 0..<20 {
            let start = ContinuousClock.Instant.now
            await session.refreshProxies()
            let end = ContinuousClock.Instant.now
            samplesMs.append(Self.milliseconds(start.duration(to: end)))
        }

        #expect(session.proxyGroups.count == 20)
        #expect(session.nodesByName.count == 2_021)
        Self.report(name: "proxy_snapshot_2000_nodes", samplesMs: samplesMs)
        session.detach()
    }

    @Test func connectionDeltaMerge1000Connections60Ticks() {
        let snapshots = SyntheticData.connectionSnapshots(connectionCount: 1_000, ticks: 60)
        var merger = ConnectionDeltaMerger()
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(snapshots.count)
        var lastSummary: ConnectionDeltaSummary?

        for snapshot in snapshots {
            let start = ContinuousClock.Instant.now
            lastSummary = merger.merge(snapshot, elapsed: .seconds(1))
            let end = ContinuousClock.Instant.now
            samplesMs.append(Self.milliseconds(start.duration(to: end)))
        }

        #expect(lastSummary?.activeCount == 1_000)
        #expect(!(lastSummary?.exitShares.isEmpty ?? true))
        Self.report(name: "connection_delta_1000_60ticks", samplesMs: samplesMs)
    }

    @Test func trafficRingBuffer72SamplesHighFrequencyAppend() {
        var buffer = TrafficRingBuffer(capacity: 72)
        let batchSize = 1_000
        let batchCount = 60
        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(batchCount)

        for batch in 0..<batchCount {
            let start = ContinuousClock.Instant.now
            for index in 0..<batchSize {
                let value = batch * batchSize + index
                buffer.append(TrafficSample(up: value, down: value * 2, upTotal: value, downTotal: value * 2))
            }
            let end = ContinuousClock.Instant.now
            samplesMs.append(Self.milliseconds(start.duration(to: end)))
        }

        #expect(buffer.count == 72)
        #expect(buffer.samples.count == 72)
        Self.report(name: "traffic_ring_buffer_72_x1000", samplesMs: samplesMs)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1_000.0 + Double(attoseconds) / 1e15
    }

    private static func report(name: String, samplesMs: [Double]) {
        guard !samplesMs.isEmpty else { return }
        let sorted = samplesMs.sorted()
        let avg = samplesMs.reduce(0, +) / Double(samplesMs.count)
        let p95Index = min(sorted.count - 1, Int((Double(sorted.count - 1) * 0.95).rounded(.up)))
        let p95 = sorted[p95Index]
        let maxMs = sorted.last ?? 0
        let line = String(
            format: "BENCH %-32s n=%3d avg=%.3f ms p95=%.3f ms max=%.3f ms\n",
            (name as NSString).utf8String ?? "",
            samplesMs.count,
            avg,
            p95,
            maxMs
        )
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}

private enum SyntheticData {
    static func proxySnapshot(nodeCount: Int, groupCount: Int) -> ProxySnapshot {
        var proxies: [String: ProxyNode] = [:]
        proxies.reserveCapacity(nodeCount + groupCount + 1)

        var nodeNames: [String] = []
        nodeNames.reserveCapacity(nodeCount)
        for index in 0..<nodeCount {
            let name = String(format: "node-%04d", index)
            nodeNames.append(name)
            proxies[name] = ProxyNode(
                name: name,
                type: "Shadowsocks",
                history: [DelayPoint(time: "2026-12-06T11:23:37Z", delay: 20 + (index % 200))],
                now: nil,
                all: nil,
                fixed: nil
            )
        }

        var groupNames: [String] = []
        groupNames.reserveCapacity(groupCount)
        let chunkSize = max(1, nodeCount / groupCount)
        for groupIndex in 0..<groupCount {
            let groupName = String(format: "Group-%02d", groupIndex)
            groupNames.append(groupName)
            let start = groupIndex * chunkSize
            let end = groupIndex == groupCount - 1 ? nodeCount : min(nodeCount, start + chunkSize)
            let members = Array(nodeNames[start..<end])
            let type = ["Selector", "URLTest", "Fallback", "LoadBalance"][groupIndex % 4]
            proxies[groupName] = ProxyNode(
                name: groupName,
                type: type,
                history: [],
                now: type == "LoadBalance" ? nil : members.first,
                all: members,
                fixed: nil
            )
        }

        proxies["GLOBAL"] = ProxyNode(
            name: "GLOBAL",
            type: "Selector",
            history: [],
            now: groupNames.first,
            all: ["DIRECT", "REJECT"] + groupNames + nodeNames,
            fixed: nil
        )

        return ProxySnapshot(proxies: proxies)
    }

    static func connectionSnapshots(connectionCount: Int, ticks: Int) -> [ConnectionSnapshot] {
        let exits = ["Tokyo-01", "Singapore-02", "HongKong-03", "DIRECT", "REJECT"]
        var snapshots: [ConnectionSnapshot] = []
        snapshots.reserveCapacity(ticks)

        var uploadTotals = Array(repeating: 0, count: connectionCount)
        var downloadTotals = Array(repeating: 0, count: connectionCount)

        for tick in 0..<ticks {
            var connections: [Connection] = []
            connections.reserveCapacity(connectionCount)
            var totalUp = 0
            var totalDown = 0

            for index in 0..<connectionCount {
                // Simulate 5% connection churn per tick by rotating the ID suffix.
                let generation = tick > 0 && (index % 20 == tick % 20) ? tick : (tick / 20)
                if tick > 0 && (index % 20 == tick % 20) {
                    uploadTotals[index] = 0
                    downloadTotals[index] = 0
                }
                uploadTotals[index] += 256 + (index % 17) * 64
                downloadTotals[index] += 2_048 + (index % 31) * 512
                totalUp += uploadTotals[index]
                totalDown += downloadTotals[index]

                let exit = exits[index % exits.count]
                connections.append(
                    Connection(
                        id: "conn-\(index)-\(generation)",
                        upload: uploadTotals[index],
                        download: downloadTotals[index],
                        start: "2026-12-06T11:23:39Z",
                        chains: [exit, "Proxy"],
                        rule: "MATCH",
                        rulePayload: "",
                        metadata: ConnectionMetadata(
                            network: "tcp",
                            type: "HTTPS",
                            sourceIP: "127.0.0.1",
                            sourcePort: String(40_000 + (index % 10_000)),
                            destinationIP: "1.1.1.1",
                            destinationPort: "443",
                            host: "host-\(index % 50).example.com",
                            process: "curl",
                            processPath: "/usr/bin/curl"
                        )
                    ))
            }

            snapshots.append(
                ConnectionSnapshot(
                    downloadTotal: totalDown,
                    uploadTotal: totalUp,
                    memory: 32_000_000 + tick * 1_024,
                    connections: connections
                ))
        }

        return snapshots
    }
}
