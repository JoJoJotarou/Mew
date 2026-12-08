public enum LaunchAtLoginError: Error, Sendable {
    case failed(any Error)
}

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case disabled
    /// Registered, but the user turned it off in System Settings, and only System
    /// Settings can turn it back on.
    case requiresApproval
}

/// Registers or unregisters the app as a login item.
@MainActor
public protocol LaunchAtLoginService: AnyObject {
    var status: LaunchAtLoginStatus { get }
    func setEnabled(_ enabled: Bool) throws(LaunchAtLoginError)
    func openLoginItemsSettings()
}
