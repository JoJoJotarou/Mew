import Foundation
import Observation
import Platform
import Sparkle

/// Sparkle's standard updater. Created dormant in `init()` and started via `start()`
/// after app launch; Debug builds never start Sparkle.
@MainActor
@Observable
public final class LiveUpdaterService: UpdaterService {
    public private(set) var canCheckForUpdates = false
    public var automaticallyChecksForUpdates: Bool {
        didSet {
            guard controller.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates
            else { return }
            controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var automaticChecksObservation: NSKeyValueObservation?

    public init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) {
            [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.canCheckForUpdates = updater.canCheckForUpdates
            }
        }
        automaticChecksObservation = controller.updater.observe(\.automaticallyChecksForUpdates, options: [.new]) {
            [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
            }
        }
    }

    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        #if !DEBUG
            controller.startUpdater()
        #endif
    }

    public func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
