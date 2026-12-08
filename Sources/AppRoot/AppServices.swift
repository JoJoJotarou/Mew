import Foundation
import Mihomo
import Platform
import Profiles
import Runtime

/// All services injected from the app's composition root (`MainApp`). Group services by
/// domain here so `AppModel.init` does not grow an argument per service.
@MainActor
public struct AppServices {
    public let platform: PlatformServices
    public let subscriptionStore: any SubscriptionStore
    public let subscriptionUpdater: any SubscriptionUpdating
    public let coreProcess: any CoreProcess
    public let trafficLedgerStore: any TrafficLedgerStore
    public let openLogsFolder: @MainActor () -> Void

    public init(
        platform: PlatformServices,
        subscriptionStore: any SubscriptionStore,
        subscriptionUpdater: any SubscriptionUpdating,
        coreProcess: any CoreProcess,
        trafficLedgerStore: any TrafficLedgerStore,
        openLogsFolder: @escaping @MainActor () -> Void
    ) {
        self.platform = platform
        self.subscriptionStore = subscriptionStore
        self.subscriptionUpdater = subscriptionUpdater
        self.coreProcess = coreProcess
        self.trafficLedgerStore = trafficLedgerStore
        self.openLogsFolder = openLogsFolder
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock(),
            subscriptionStore: any SubscriptionStore = MockSubscriptionStore(),
            subscriptionUpdater: any SubscriptionUpdating = MockSubscriptionUpdater(),
            coreProcess: any CoreProcess = MockCoreProcess(),
            trafficLedgerStore: any TrafficLedgerStore = MockTrafficLedgerStore(),
            openLogsFolder: @escaping @MainActor () -> Void = {}
        ) -> Self {
            Self(
                platform: platform,
                subscriptionStore: subscriptionStore,
                subscriptionUpdater: subscriptionUpdater,
                coreProcess: coreProcess,
                trafficLedgerStore: trafficLedgerStore,
                openLogsFolder: openLogsFolder
            )
        }
    #endif
}
