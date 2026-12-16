/// The effective core configuration whose macOS network state must be verified.
public struct TUNVerificationRequest: Sendable, Equatable {
    public let device: String
    public let dnsAddress: String
    public let routeExcludeAddresses: [String]
    public let ipv6Enabled: Bool

    public init(
        device: String,
        dnsAddress: String,
        routeExcludeAddresses: [String] = [],
        ipv6Enabled: Bool = false
    ) {
        self.device = device
        self.dnsAddress = dnsAddress
        self.routeExcludeAddresses = routeExcludeAddresses
        self.ipv6Enabled = ipv6Enabled
    }
}

public struct TUNVerificationResult: Sendable, Equatable {
    public let interfaceReady: Bool
    public let routesReady: Bool
    public let dnsReady: Bool

    public var isReady: Bool { interfaceReady && routesReady && dnsReady }

    public init(interfaceReady: Bool, routesReady: Bool, dnsReady: Bool) {
        self.interfaceReady = interfaceReady
        self.routesReady = routesReady
        self.dnsReady = dnsReady
    }
}

/// Read-only verification of the interface, selected routes, and effective system DNS.
public protocol TUNVerifying: Sendable {
    func verify(_ request: TUNVerificationRequest) async throws -> TUNVerificationResult
}
