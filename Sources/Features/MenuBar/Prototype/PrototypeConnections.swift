/// Simulated mihomo connections for the prototype: each second's bytes spread over the
/// flows the mode and the groups' picks produce, as cumulative counters the way
/// `/connections` reports them. Seeded, so renders and tests see the same numbers.
struct PrototypeConnections {
    /// Traffic that takes one chain: its share of the bytes and how many connections carry it.
    struct Flow: Equatable {
        let chains: [String]
        let weight: Double
        let connections: Int
    }

    /// One connection of each flow is short-lived and reopens under a new id this often.
    static let churnSeconds = 7

    private var counters: [String: (upload: Int64, download: Int64)] = [:]
    private var random = SplitMix64(seed: 0xC0_FFEE)
    private var second = 0

    /// The connections open after `sample`'s bytes moved through `flows`. A flow's
    /// connections are named after its chain, so when a pick changes the old ones close
    /// and new ones open, as they do in mihomo.
    mutating func advance(by sample: TrafficSample, through flows: [Flow]) -> [MihomoConnection] {
        second += 1
        let totalWeight = flows.reduce(0) { $0 + $1.weight }
        var open: [String: (upload: Int64, download: Int64)] = [:]
        var connections: [MihomoConnection] = []
        for flow in flows {
            let key = flow.chains.joined(separator: " > ")
            let jitters = (0..<flow.connections).map { _ in 0.5 + random.unit() }
            let jitterTotal = jitters.reduce(0, +)
            let flowShare = totalWeight > 0 ? flow.weight / totalWeight : 0
            for (index, jitter) in jitters.enumerated() {
                let generation = index == 0 ? second / Self.churnSeconds : 0
                let id = "\(key) #\(index).\(generation)"
                let fraction = flowShare * jitter / jitterTotal
                var counter = counters[id] ?? (0, 0)
                counter.upload += Int64((sample.upload * fraction).rounded())
                counter.download += Int64((sample.download * fraction).rounded())
                open[id] = counter
                connections.append(
                    MihomoConnection(id: id, chains: flow.chains, upload: counter.upload, download: counter.download))
            }
        }
        counters = open
        return connections
    }
}
