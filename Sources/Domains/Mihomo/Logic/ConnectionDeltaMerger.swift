/// A tracked connection enriched with instantaneous per-second upload/download rates.
public struct TrackedConnection: Equatable, Sendable, Identifiable {
    public var id: String { connection.id }
    public let connection: Connection
    public let uploadRate: Double
    public let downloadRate: Double

    public init(connection: Connection, uploadRate: Double, downloadRate: Double) {
        self.connection = connection
        self.uploadRate = uploadRate
        self.downloadRate = downloadRate
    }
}

/// Output of one incremental `ConnectionDeltaMerger` pass, ready to deliver to `@MainActor`.
public struct ConnectionDeltaSummary: Equatable, Sendable {
    public let connections: [TrackedConnection]
    public let activeCount: Int
    public let memory: Int
    public let exitShares: [ExitShare]
    public let isIdle: Bool

    public init(
        connections: [TrackedConnection],
        activeCount: Int,
        memory: Int,
        exitShares: [ExitShare],
        isIdle: Bool
    ) {
        self.connections = connections
        self.activeCount = activeCount
        self.memory = memory
        self.exitShares = exitShares
        self.isIdle = isIdle
    }
}

/// Incrementally merges `ConnectionSnapshot` updates by `Connection.id`, preserving stable
/// ordering for existing entries, calculating per-connection rates, and aggregating exit
/// traffic shares. Designed to run off `@MainActor`.
public struct ConnectionDeltaMerger: Sendable {
    public private(set) var connections: [TrackedConnection] = []

    private var hasBaseline = false
    private var exitTraffic: ExitTraffic

    public init(exitTraffic: ExitTraffic = ExitTraffic()) {
        self.exitTraffic = exitTraffic
    }

    public mutating func reset() {
        connections = []
        hasBaseline = false
        exitTraffic.reset()
    }

    /// Merges the next snapshot `elapsed` after the previous one and returns a summary.
    public mutating func merge(_ snapshot: ConnectionSnapshot, elapsed: Duration = .seconds(1))
        -> ConnectionDeltaSummary
    {
        let seconds = TrafficMath.durationSeconds(elapsed)
        var incomingByID = [String: Connection](minimumCapacity: snapshot.connections.count)
        for connection in snapshot.connections {
            incomingByID[connection.id] = connection
        }

        var nextConnections: [TrackedConnection] = []
        nextConnections.reserveCapacity(snapshot.connections.count)

        for existing in connections {
            guard let updated = incomingByID.removeValue(forKey: existing.id) else { continue }
            let uploadDelta = TrafficMath.byteDelta(updated.upload, since: existing.connection.upload)
            let downloadDelta = TrafficMath.byteDelta(updated.download, since: existing.connection.download)
            let uploadRate = seconds > 0 ? Double(uploadDelta) / seconds : 0
            let downloadRate = seconds > 0 ? Double(downloadDelta) / seconds : 0
            nextConnections.append(
                TrackedConnection(
                    connection: updated,
                    uploadRate: uploadRate,
                    downloadRate: downloadRate
                ))
        }

        for connection in snapshot.connections {
            guard incomingByID.removeValue(forKey: connection.id) != nil else { continue }
            let uploadRate: Double
            let downloadRate: Double
            if hasBaseline, seconds > 0 {
                uploadRate = Double(max(connection.upload, 0)) / seconds
                downloadRate = Double(max(connection.download, 0)) / seconds
            } else {
                uploadRate = 0
                downloadRate = 0
            }
            nextConnections.append(
                TrackedConnection(
                    connection: connection,
                    uploadRate: uploadRate,
                    downloadRate: downloadRate
                ))
        }

        hasBaseline = true
        connections = nextConnections

        exitTraffic.ingest(snapshot.connections, elapsed: elapsed)
        let exitShares = exitTraffic.exits()

        return ConnectionDeltaSummary(
            connections: nextConnections,
            activeCount: nextConnections.count,
            memory: snapshot.memory,
            exitShares: exitShares,
            isIdle: exitTraffic.isIdle
        )
    }
}
