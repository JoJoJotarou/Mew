import Platform
import Profiles

/// All services injected from the app's composition root (`MainApp`). Group services by
/// domain here so `AppModel.init` does not grow an argument per service.
@MainActor
public struct AppServices {
    public let platform: PlatformServices
    public let subscriptionStore: any SubscriptionStore
    public let subscriptionUpdater: any SubscriptionUpdating

    public init(
        platform: PlatformServices,
        subscriptionStore: any SubscriptionStore,
        subscriptionUpdater: any SubscriptionUpdating
    ) {
        self.platform = platform
        self.subscriptionStore = subscriptionStore
        self.subscriptionUpdater = subscriptionUpdater
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock(),
            subscriptionStore: any SubscriptionStore = MockSubscriptionStore(),
            subscriptionUpdater: any SubscriptionUpdating = MockSubscriptionUpdater()
        ) -> Self {
            Self(
                platform: platform,
                subscriptionStore: subscriptionStore,
                subscriptionUpdater: subscriptionUpdater
            )
        }
    #endif
}
