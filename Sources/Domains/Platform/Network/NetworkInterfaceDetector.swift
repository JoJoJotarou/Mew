import Foundation

/// Classification of a locally detected VPN or virtual tunnel interface.
public enum DetectedVPNKind: Sendable, Equatable {
    /// Matches a built-in bypass preset (identified by `BypassPresetID.rawValue`).
    case knownPreset(presetID: String)
    /// An active tunnel with specific private/ULA subnets that can be bypassed individually.
    case unrecognizedSubnet(interfaceName: String, subnets: [String])
    /// Another active TUN interface likely claiming default/global routing that may conflict with Mew TUN.
    case competingGlobalTUN(interfaceName: String)
}

/// A locally detected VPN or tunnel interface and its suggested bypass configuration.
public struct DetectedVPN: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let interfaceName: String
    public let kind: DetectedVPNKind
    public let suggestedEntries: [String]

    public init(
        id: String,
        name: String,
        interfaceName: String,
        kind: DetectedVPNKind,
        suggestedEntries: [String]
    ) {
        self.id = id
        self.name = name
        self.interfaceName = interfaceName
        self.kind = kind
        self.suggestedEntries = suggestedEntries
    }
}

/// Read-only detector for local VPN and virtual tunnel interfaces.
public protocol NetworkInterfaceDetector: Sendable {
    /// Inspects active local network interfaces without mutating system state, ignoring any
    /// interface names in `excludingInterfaces` (such as Mew's own active TUN device).
    func detectVPNs(excludingInterfaces: Set<String>) -> [DetectedVPN]
}

extension NetworkInterfaceDetector {
    public func detectVPNs() -> [DetectedVPN] {
        detectVPNs(excludingInterfaces: [])
    }
}
