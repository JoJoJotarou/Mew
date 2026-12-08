import Platform
import ServiceManagement

/// Manages the app's login item via `SMAppService.mainApp`.
@MainActor
public final class LiveLaunchAtLoginService: LaunchAtLoginService {
    public init() {}

    // Users can change the item in System Settings, so the status is the only truth.
    public var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .disabled
        @unknown default: .disabled
        }
    }

    public func setEnabled(_ enabled: Bool) throws(LaunchAtLoginError) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            throw .failed(error)
        }
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
