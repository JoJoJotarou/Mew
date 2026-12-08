import Observation

/// Checks for and installs app updates. Implementations are `@Observable`, so views
/// reading `canCheckForUpdates` refresh automatically.
@MainActor
public protocol UpdaterService: AnyObject, Observable {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var availableUpdateVersion: String? { get }
    func start()
    func checkForUpdates()
}
