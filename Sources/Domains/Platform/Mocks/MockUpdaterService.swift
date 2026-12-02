#if DEBUG
    import Observation

    /// Stands in for Sparkle in previews, tests and `UI_TESTING=1`.
    @MainActor
    @Observable
    public final class MockUpdaterService: UpdaterService {
        public var canCheckForUpdates: Bool
        public var automaticallyChecksForUpdates: Bool
        public private(set) var startCount = 0
        public private(set) var checkCount = 0

        public init(canCheckForUpdates: Bool = true, automaticallyChecksForUpdates: Bool = true) {
            self.canCheckForUpdates = canCheckForUpdates
            self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }

        public func start() {
            startCount += 1
        }

        public func checkForUpdates() {
            checkCount += 1
        }
    }
#endif
