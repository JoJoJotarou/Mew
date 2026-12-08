import OSLog
import Observation
import Platform

/// Holds the Launch at Login switch's state and forwards changes to `LaunchAtLoginService`.
@Observable
public final class LaunchAtLoginModel {
    public private(set) var status: LaunchAtLoginStatus
    public private(set) var failed = false
    @ObservationIgnored private let service: any LaunchAtLoginService

    public init(service: any LaunchAtLoginService) {
        self.service = service
        status = service.status
    }

    public func refresh() {
        let updated = service.status
        if updated != status {
            failed = false
        }
        status = updated
    }

    public func setEnabled(_ enabled: Bool) {
        do {
            try service.setEnabled(enabled)
            failed = false
        } catch {
            Log.settings.error("launch at login: \(String(describing: error), privacy: .private)")
            failed = true
        }
        status = service.status
    }

    public func openLoginItemsSettings() {
        failed = false
        service.openLoginItemsSettings()
    }
}
