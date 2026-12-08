#if DEBUG
    import Observation

    /// In-memory `NotificationService` for unit tests, previews, and `UI_TESTING=1`.
    @MainActor
    @Observable
    public final class MockNotificationService: NotificationService {
        public private(set) var posted: [AppNotification] = []
        public var failure: NotificationError?

        public init() {}

        public func post(_ notification: AppNotification) async throws(NotificationError) {
            if let failure {
                throw failure
            }
            posted.append(notification)
        }
    }
#endif
