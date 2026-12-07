import Platform
import Profiles

/// All services injected from the app's composition root (`MainApp`). Group services by
/// domain here so `AppModel.init` does not grow an argument per service.
@MainActor
public struct AppServices {
    public let platform: PlatformServices
    public let subscriptionStore: any SubscriptionStore

    public init(platform: PlatformServices, subscriptionStore: any SubscriptionStore) {
        self.platform = platform
        self.subscriptionStore = subscriptionStore
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock(),
            subscriptionStore: any SubscriptionStore = MockSubscriptionStore()
        ) -> Self {
            Self(platform: platform, subscriptionStore: subscriptionStore)
        }
    #endif
}
