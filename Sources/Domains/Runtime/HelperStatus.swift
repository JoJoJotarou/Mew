import Foundation

/// Registration state of Mew's privileged LaunchDaemon helper (`SMAppService`).
public enum HelperRegistrationStatus: Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

/// Lightweight metadata returned by the root helper's `ping` command.
public struct HelperPingInfo: Sendable, Equatable {
    public static let expectedProtocolVersion = 1

    public let protocolVersion: Int
    public let helperPID: Int32
    public let bundleIdentifier: String
    public let hostAppBundlePath: String?

    public init(
        protocolVersion: Int,
        helperPID: Int32,
        bundleIdentifier: String,
        hostAppBundlePath: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.helperPID = helperPID
        self.bundleIdentifier = bundleIdentifier
        self.hostAppBundlePath = hostAppBundlePath
    }

    /// Returns `true` iff the helper speaks `expectedProtocolVersion` and, when an expected host
    /// app bundle path is supplied, belongs to that exact bundle.
    public func matches(
        expectedProtocolVersion: Int = HelperPingInfo.expectedProtocolVersion,
        expectedHostAppBundlePath: String?
    ) -> Bool {
        guard protocolVersion == expectedProtocolVersion else {
            return false
        }
        if let expectedHostAppBundlePath {
            return hostAppBundlePath == expectedHostAppBundlePath
        }
        return true
    }
}

/// Metadata returned by the root helper's `startCore` command.
public struct HelperStartCoreInfo: Sendable, Equatable {
    public let pid: Int32
    public let forwardingMarkerPath: String?

    public init(pid: Int32, forwardingMarkerPath: String? = nil) {
        self.pid = pid
        self.forwardingMarkerPath = forwardingMarkerPath
    }
}

/// Typed errors surfaced by `HelperClient`.
public enum HelperClientError: Error, Sendable, Equatable {
    case unavailable
    case notApproved
    case connectionInterrupted
    case invalidResponse(String)
    case remoteError(code: String, message: String)
}

/// Client interface for managing and communicating with Mew's privileged `network-helper` daemon.
public protocol HelperClient: Sendable {
    func registrationStatus() async -> HelperRegistrationStatus
    func register() async throws(HelperClientError)
    func unregister() async throws(HelperClientError)
    func ping() async throws(HelperClientError) -> HelperPingInfo
    func startCore(
        binaryPath: String,
        binarySHA256: String,
        configData: Data,
        ports: CorePorts,
        secret: String
    ) async throws(HelperClientError) -> HelperStartCoreInfo
    func stopCore() async throws(HelperClientError)
    func setSystemProxy(host: String, mixedPort: UInt16, bypassDomains: [String]) async throws(HelperClientError)
    func restoreSystemProxy() async throws(HelperClientError)
    func publishDNS(serverAddresses: [String]) async throws(HelperClientError)
    func clearDNS() async throws(HelperClientError)
    func openLoginItemsSettings() async
}
