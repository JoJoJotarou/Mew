import Notes
import NotesFeature
import Observation
import Platform
import SettingsFeature

/// Root of the model tree: owns shared app-wide models, builds per-window models on
/// demand, and runs one-shot startup side effects in `start()` after launch finishes.
@Observable
public final class AppModel {
    public let notes: NotesModel
    public let settings: SettingsModel
    public var updater: any UpdaterService { services.platform.updater }

    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var hasStarted = false

    public init(services: AppServices) {
        self.services = services
        notes = NotesModel(service: services.noteService)
        settings = SettingsModel(platform: services.platform)
    }

    /// Runs post-launch side effects once (called from `AppDelegate.applicationDidFinishLaunching`).
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        services.platform.appearance.apply(services.platform.preferences[.appearance])
        services.platform.updater.start()
    }

    /// Factory for scenes that need independent per-window state instead of sharing `notes`.
    public func makeNotesModel() -> NotesModel {
        NotesModel(service: services.noteService)
    }
}
