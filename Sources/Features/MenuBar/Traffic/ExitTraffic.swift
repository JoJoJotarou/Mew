/// One open connection as mihomo's `/connections` lists it: cumulative bytes since it
/// opened, and the chain it took.
struct MihomoConnection: Hashable, Sendable {
    let id: String
    /// The proxy that actually carried it first, then each group that picked it, the
    /// outermost (the rule's target) last. mihomo's `Chain.Last()` is `chains[0]`.
    let chains: [String]
    let upload: Int64
    let download: Int64
}

/// Where traffic left over the last few seconds.
struct ExitShare: Equatable, Sendable {
    /// The proxy it left through, or `ExitTraffic.direct`.
    let name: String
    /// The proxies this exit dials through before it, nearest 本机 first: a relay's
    /// landing proxy dials through its first hop. Empty for an ordinary node.
    let via: [String]
    /// Bytes per second, averaged over the window.
    let rate: TrafficSample
    /// Of all bytes over the window, 0...1.
    let share: Double

    var isDirect: Bool { name == ExitTraffic.direct }
}

/// Turns per-second snapshots of mihomo's connections into per-exit rates and shares.
///
/// Rate is each connection's byte delta since the previous snapshot, summed by exit
/// (`chains[0]`). DIRECT is an exit like any other; REJECT moves nothing anywhere, so it
/// is left out. Shares average the last `window` snapshots, so the hero's top exit does
/// not flicker on one busy second.
struct ExitTraffic {
    static let direct = "DIRECT"
    static let rejected: Set<String> = ["REJECT", "REJECT-DROP"]

    /// Snapshots the shares average over.
    let window: Int
    /// Quiet snapshots in a row before the traffic counts as idle.
    let idleAfter: Int
    /// Below this many bytes per second a snapshot is quiet: keep-alives, a DNS lookup.
    let quietBelow: Double

    /// The latest interval's total, every exit together.
    private(set) var current: TrafficSample = .zero
    private(set) var connectionCount = 0
    private(set) var quietSnapshots = 0

    private var previous: [String: (upload: Int64, download: Int64)]?
    /// Bytes per second by exit, one entry per interval, newest last.
    private var intervals: [[String: TrafficSample]] = []

    init(window: Int = 5, idleAfter: Int = 3, quietBelow: Double = 512) {
        self.window = window
        self.idleAfter = idleAfter
        self.quietBelow = quietBelow
    }

    /// No traffic worth showing for `idleAfter` snapshots.
    var isIdle: Bool { quietSnapshots >= idleAfter }

    /// Takes the next snapshot, `elapsed` after the previous one. The first only sets the
    /// baseline: a connection's bytes so far may be hours old.
    mutating func ingest(_ connections: [MihomoConnection], elapsed: Duration) {
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        var counters: [String: (upload: Int64, download: Int64)] = [:]
        var rates: [String: TrafficSample] = [:]
        for connection in connections {
            counters[connection.id] = (connection.upload, connection.download)
            guard let previous, seconds > 0, let exit = connection.chains.first,
                !Self.rejected.contains(exit)
            else { continue }
            // A connection that opened since the last snapshot moved all its bytes in this
            // interval. A counter only grows; one that went down is a new connection under
            // a reused id.
            let before = previous[connection.id]
            let upload = Self.delta(connection.upload, since: before?.upload)
            let download = Self.delta(connection.download, since: before?.download)
            rates[exit, default: .zero].upload += Double(upload) / seconds
            rates[exit, default: .zero].download += Double(download) / seconds
        }
        let isBaseline = previous == nil
        previous = counters
        connectionCount = connections.count
        guard !isBaseline else { return }
        intervals.append(rates)
        intervals.removeFirst(max(intervals.count - window, 0))
        current = rates.values.reduce(.zero) {
            TrafficSample(upload: $0.upload + $1.upload, download: $0.download + $1.download)
        }
        quietSnapshots = current.upload + current.download < quietBelow ? quietSnapshots + 1 : 0
    }

    /// Every exit that moved bytes in the window, largest share first (ties by name).
    /// `dialers` maps a proxy to the one it dials through, as a relay's landing proxy
    /// dials its first hop; the caller knows its config, mihomo's connections do not say.
    func exits(dialers: [String: String] = [:]) -> [ExitShare] {
        var totals: [String: TrafficSample] = [:]
        for interval in intervals {
            for (exit, rate) in interval {
                totals[exit, default: .zero].upload += rate.upload
                totals[exit, default: .zero].download += rate.download
            }
        }
        let all = totals.values.reduce(0) { $0 + $1.upload + $1.download }
        guard all > 0 else { return [] }
        let count = Double(intervals.count)
        return totals.compactMap { exit, total -> ExitShare? in
            let bytes = total.upload + total.download
            guard bytes > 0 else { return nil }
            return ExitShare(
                name: exit,
                via: Self.hops(before: exit, dialers: dialers),
                rate: TrafficSample(upload: total.upload / count, download: total.download / count),
                share: bytes / all
            )
        }
        .sorted { $0.share != $1.share ? $0.share > $1.share : $0.name < $1.name }
    }

    private static func delta(_ value: Int64, since before: Int64?) -> Int64 {
        guard let before, value >= before else { return max(value, 0) }
        return value - before
    }

    /// The dialer chain in front of `exit`, nearest 本机 first; a loop stops it.
    private static func hops(before exit: String, dialers: [String: String]) -> [String] {
        var hops: [String] = []
        var name = exit
        while let next = dialers[name], next != exit, !hops.contains(next) {
            hops.insert(next, at: 0)
            name = next
        }
        return hops
    }
}
