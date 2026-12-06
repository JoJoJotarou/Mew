/// mihomo's answer to `GET /proxies/{name}/delay`: the last test's latency in milliseconds.
public struct ProxyDelay: Equatable, Sendable, Decodable {
    /// Milliseconds.
    public let delay: Int

    public init(delay: Int) {
        self.delay = delay
    }
}

/// mihomo's answer to `GET /group/{name}/delay`: the latency in milliseconds of every member whose
/// test succeeded, by name. A member whose test failed is not in the map.
/// The body is that map itself, so it needs no type of its own.
public typealias GroupDelays = [String: Int]
