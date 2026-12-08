/// Instantaneous or averaged upload and download throughput in bytes per second.
public struct TrafficRate: Hashable, Sendable {
    public var upload: Double
    public var download: Double

    public static let zero = TrafficRate(upload: 0, download: 0)

    public init(upload: Double, download: Double) {
        self.upload = upload
        self.download = download
    }

    public var total: Double { upload + download }
}

/// One exit proxy's averaged throughput and share of traffic over the smoothing window.
public struct ExitShare: Equatable, Sendable {
    /// The exit proxy name, or `ExitTraffic.direct`.
    public let name: String
    /// Bytes per second, averaged over the window.
    public let rate: TrafficRate
    /// Proportion of all traffic over the window, in `0...1`.
    public let share: Double

    public init(name: String, rate: TrafficRate, share: Double) {
        self.name = name
        self.rate = rate
        self.share = share
    }

    public var isDirect: Bool { name == ExitTraffic.direct }
}

/// Turns per-second snapshots of `Connection` into per-exit rates and shares.
///
/// Rate is each connection's byte delta since the previous snapshot, summed by exit
/// (`chains[0]`). `DIRECT` is an exit like any other; `REJECT` and `REJECT-DROP` move no
/// traffic and are excluded. Shares average over the last `window` snapshots so the top exit
/// does not flicker on a single burst.
public struct ExitTraffic: Sendable {
    public static let direct = "DIRECT"
    public static let rejected: Set<String> = ["REJECT", "REJECT-DROP"]

    /// Snapshots the shares average over.
    public let window: Int
    /// Quiet snapshots in a row before traffic counts as idle.
    public let idleAfter: Int
    /// Total bytes per second below which a snapshot counts as quiet.
    public let quietBelow: Double

    /// Latest interval's total throughput across all counted exits.
    public private(set) var current: TrafficRate = .zero
    public private(set) var quietSnapshots = 0

    private var previous: [String: (upload: Int, download: Int)]?
    /// Bytes per second by exit, one entry per interval, newest last.
    private var intervals: [[String: TrafficRate]] = []

    public init(window: Int = 5, idleAfter: Int = 3, quietBelow: Double = 512) {
        precondition(window > 0, "ExitTraffic window must be positive")
        precondition(idleAfter > 0, "ExitTraffic idleAfter must be positive")
        self.window = window
        self.idleAfter = idleAfter
        self.quietBelow = quietBelow
    }

    /// True after `idleAfter` consecutive quiet intervals.
    public var isIdle: Bool { quietSnapshots >= idleAfter }

    /// Clears accumulated baseline and history.
    public mutating func reset() {
        current = .zero
        quietSnapshots = 0
        previous = nil
        intervals = []
    }

    /// Takes the next snapshot `elapsed` after the previous one. The first snapshot only
    /// establishes the baseline, because existing connections may carry old cumulative bytes.
    public mutating func ingest(_ connections: [Connection], elapsed: Duration) {
        let seconds = TrafficMath.durationSeconds(elapsed)
        guard seconds > 0 else {
            if previous == nil {
                var counters = [String: (upload: Int, download: Int)](minimumCapacity: connections.count)
                for connection in connections {
                    counters[connection.id] = (connection.upload, connection.download)
                }
                previous = counters
            }
            return
        }
        var counters = [String: (upload: Int, download: Int)](minimumCapacity: connections.count)
        var rates: [String: TrafficRate] = [:]
        for connection in connections {
            counters[connection.id] = (connection.upload, connection.download)
            guard let previous, let exit = connection.chains.first, !Self.rejected.contains(exit) else { continue }
            let before = previous[connection.id]
            let upload = TrafficMath.byteDelta(connection.upload, since: before?.upload)
            let download = TrafficMath.byteDelta(connection.download, since: before?.download)
            rates[exit, default: .zero].upload += Double(upload) / seconds
            rates[exit, default: .zero].download += Double(download) / seconds
        }
        let isBaseline = previous == nil
        previous = counters
        guard !isBaseline else { return }
        intervals.append(rates)
        if intervals.count > window {
            intervals.removeFirst(intervals.count - window)
        }
        current = rates.values.reduce(.zero) {
            TrafficRate(upload: $0.upload + $1.upload, download: $0.download + $1.download)
        }
        quietSnapshots = current.total < quietBelow ? quietSnapshots + 1 : 0
    }

    /// Exits that moved bytes in the current window, largest share first (ties by name).
    public func exits() -> [ExitShare] {
        var totals: [String: TrafficRate] = [:]
        for interval in intervals {
            for (exit, rate) in interval {
                totals[exit, default: .zero].upload += rate.upload
                totals[exit, default: .zero].download += rate.download
            }
        }
        let all = totals.values.reduce(0) { $0 + $1.total }
        guard all > 0 else { return [] }
        let count = Double(intervals.count)
        return totals.compactMap { exit, total -> ExitShare? in
            let bytes = total.total
            guard bytes > 0 else { return nil }
            return ExitShare(
                name: exit,
                rate: TrafficRate(upload: total.upload / count, download: total.download / count),
                share: bytes / all
            )
        }
        .sorted { $0.share != $1.share ? $0.share > $1.share : $0.name < $1.name }
    }
}
