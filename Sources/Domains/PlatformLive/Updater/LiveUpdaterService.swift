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
    public private(set) var availableUpdateVersion: String?
    public var automaticallyChecksForUpdates: Bool {
        didSet {
            guard controller.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates
            else { return }
            controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private let delegateProxy: UpdaterDelegateProxy
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored private var automaticChecksObservation: NSKeyValueObservation?

    public init() {
        let delegateProxy = UpdaterDelegateProxy()
        self.delegateProxy = delegateProxy
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: delegateProxy,
            userDriverDelegate: nil
        )
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        delegateProxy.onUpdateVersion = { [weak self] version in
            self?.availableUpdateVersion = version
        }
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

@MainActor
private final class UpdaterDelegateProxy: NSObject, SPUUpdaterDelegate {
    var onUpdateVersion: (@MainActor (String?) -> Void)?

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            onUpdateVersion?(version)
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated {
            onUpdateVersion?(nil)
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        MainActor.assumeIsolated {
            onUpdateVersion?(nil)
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard choice == .skip else { return }
        MainActor.assumeIsolated {
            onUpdateVersion?(nil)
        }
    }
}
