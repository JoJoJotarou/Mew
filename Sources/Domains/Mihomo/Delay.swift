/// mihomo's answer to `GET /proxies/{name}/delay`: the last test's latency in milliseconds.
public struct ProxyDelay: Equatable, Sendable, Decodable {
    /// Milliseconds; 0 when the test failed.
    public let delay: Int

    public init(delay: Int) {
        self.delay = delay
    }
}

/// mihomo's answer to `GET /group/{name}/delay`: each member's latency in milliseconds, by name.
/// The body is that map itself, so it needs no type of its own.
public typealias GroupDelays = [String: Int]
