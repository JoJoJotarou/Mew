/// The fields Mew reads from mihomo's answer to `GET /configs`; everything else in it is ignored.
public struct CoreConfigs: Equatable, Sendable, Decodable {
    /// The port the mixed (HTTP and SOCKS) inbound listens on.
    public let mixedPort: Int
    /// `rule`, `global` or `direct`.
    public let mode: String
    /// `debug`, `info`, `warning` or `error`.
    public let logLevel: String
    public let allowLan: Bool
    public let bindAddress: String
    public let tun: Tun

    public init(
        mixedPort: Int, mode: String, logLevel: String, allowLan: Bool, bindAddress: String, tun: Tun
    ) {
        self.mixedPort = mixedPort
        self.mode = mode
        self.logLevel = logLevel
        self.allowLan = allowLan
        self.bindAddress = bindAddress
        self.tun = tun
    }

    /// The `tun` block of `GET /configs`.
    public struct Tun: Equatable, Sendable, Decodable {
        /// Whether the tun inbound, which needs the root helper, is up.
        public let enable: Bool

        public init(enable: Bool) {
            self.enable = enable
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mixedPort = "mixed-port"
        case mode
        case logLevel = "log-level"
        case allowLan = "allow-lan"
        case bindAddress = "bind-address"
        case tun
    }
}
