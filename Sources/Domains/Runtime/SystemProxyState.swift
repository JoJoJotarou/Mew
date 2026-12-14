import Foundation

/// Read-only snapshot of macOS global system proxy state (`State:/Network/Global/Proxies`).
public struct SystemProxySnapshot: Equatable, Sendable {
    public var httpEnabled: Bool
    public var httpHost: String?
    public var httpPort: Int?
    public var httpsEnabled: Bool
    public var httpsHost: String?
    public var httpsPort: Int?
    public var socksEnabled: Bool
    public var socksHost: String?
    public var socksPort: Int?
    public var bypassDomains: [String]
    public var autoConfigEnabled: Bool
    public var autoDiscoveryEnabled: Bool

    public init(
        httpEnabled: Bool = false,
        httpHost: String? = nil,
        httpPort: Int? = nil,
        httpsEnabled: Bool = false,
        httpsHost: String? = nil,
        httpsPort: Int? = nil,
        socksEnabled: Bool = false,
        socksHost: String? = nil,
        socksPort: Int? = nil,
        bypassDomains: [String] = [],
        autoConfigEnabled: Bool = false,
        autoDiscoveryEnabled: Bool = false
    ) {
        self.httpEnabled = httpEnabled
        self.httpHost = httpHost
        self.httpPort = httpPort
        self.httpsEnabled = httpsEnabled
        self.httpsHost = httpsHost
        self.httpsPort = httpsPort
        self.socksEnabled = socksEnabled
        self.socksHost = socksHost
        self.socksPort = socksPort
        self.bypassDomains = bypassDomains
        self.autoConfigEnabled = autoConfigEnabled
        self.autoDiscoveryEnabled = autoDiscoveryEnabled
    }

    /// Returns `true` iff HTTP, HTTPS, and SOCKS proxies are all enabled and point to `(host, port)`,
    /// and neither PAC (`autoConfigEnabled`) nor Auto Proxy Discovery (`autoDiscoveryEnabled`) is active.
    public func matchesApplied(host: String, port: UInt16) -> Bool {
        let normalizedTarget = Self.normalizeHost(host)
        guard !normalizedTarget.isEmpty else { return false }
        let targetPort = Int(port)
        return httpEnabled
            && httpsEnabled
            && socksEnabled
            && !autoConfigEnabled
            && !autoDiscoveryEnabled
            && Self.normalizeHost(httpHost) == normalizedTarget
            && httpPort == targetPort
            && Self.normalizeHost(httpsHost) == normalizedTarget
            && httpsPort == targetPort
            && Self.normalizeHost(socksHost) == normalizedTarget
            && socksPort == targetPort
    }

    private static func normalizeHost(_ host: String?) -> String {
        guard let host else { return "" }
        return host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Read-only observer of macOS global system proxy settings.
public protocol SystemProxyMonitor: Sendable {
    func currentSnapshot() -> SystemProxySnapshot?
    var changes: AsyncStream<SystemProxySnapshot?> { get }
}
