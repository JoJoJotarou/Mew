/// mihomo's answer to `GET /version`.
public struct CoreVersion: Equatable, Sendable, Decodable {
    /// The core's build version, such as `v1.19.34`.
    public let version: String
    /// Whether this is the Meta (mihomo) build rather than a Clash Premium core.
    public let meta: Bool

    public init(version: String, meta: Bool) {
        self.version = version
        self.meta = meta
    }
}
