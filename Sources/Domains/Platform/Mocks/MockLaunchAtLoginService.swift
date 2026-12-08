#if DEBUG
    /// In-memory `LaunchAtLoginService` for previews, tests and `UI_TESTING=1`.
    @MainActor
    public final class MockLaunchAtLoginService: LaunchAtLoginService {
        public var status: LaunchAtLoginStatus
        /// Thrown by `setEnabled(_:)`, for tests of a change that fails.
        public var failure: LaunchAtLoginError?
        public private(set) var openLoginItemsSettingsCallCount = 0

        public init(status: LaunchAtLoginStatus = .disabled, failure: LaunchAtLoginError? = nil) {
            self.status = status
            self.failure = failure
        }

        public func setEnabled(_ enabled: Bool) throws(LaunchAtLoginError) {
            if let failure { throw failure }
            status = enabled ? .enabled : .disabled
        }

        public func openLoginItemsSettings() {
            openLoginItemsSettingsCallCount += 1
        }
    }
#endif
