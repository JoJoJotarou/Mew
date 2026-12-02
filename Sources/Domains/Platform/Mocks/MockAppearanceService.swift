#if DEBUG
    /// In-memory `AppearanceService` for previews, tests and `UI_TESTING=1`.
    @MainActor
    public final class MockAppearanceService: AppearanceService {
        public private(set) var applied: [Appearance] = []

        public init() {}

        public func apply(_ appearance: Appearance) {
            applied.append(appearance)
        }
    }
#endif
