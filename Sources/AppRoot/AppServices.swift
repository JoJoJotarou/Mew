import AppKit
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
    public let helperClient: any HelperClient
    public let systemProxyMonitor: any SystemProxyMonitor
    public let trafficLedgerStore: any TrafficLedgerStore
    public let openLogsFolder: @MainActor () -> Void
    public let geoUpdatedAt: @MainActor () -> Date?
    public let copyToPasteboard: @MainActor (String) -> Void

    public init(
        platform: PlatformServices,
        subscriptionStore: any SubscriptionStore,
        subscriptionUpdater: any SubscriptionUpdating,
        coreProcess: any CoreProcess,
        helperClient: any HelperClient,
        systemProxyMonitor: any SystemProxyMonitor,
        trafficLedgerStore: any TrafficLedgerStore,
        openLogsFolder: @escaping @MainActor () -> Void,
        geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
        copyToPasteboard: @escaping @MainActor (String) -> Void = AppServices.systemPasteboardCopy
    ) {
        self.platform = platform
        self.subscriptionStore = subscriptionStore
        self.subscriptionUpdater = subscriptionUpdater
        self.coreProcess = coreProcess
        self.helperClient = helperClient
        self.systemProxyMonitor = systemProxyMonitor
        self.trafficLedgerStore = trafficLedgerStore
        self.openLogsFolder = openLogsFolder
        self.geoUpdatedAt = geoUpdatedAt
        self.copyToPasteboard = copyToPasteboard
    }

    public static func systemPasteboardCopy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock(),
            subscriptionStore: any SubscriptionStore = MockSubscriptionStore(),
            subscriptionUpdater: any SubscriptionUpdating = MockSubscriptionUpdater(),
            coreProcess: any CoreProcess = MockCoreProcess(),
            helperClient: any HelperClient = MockHelperClient(status: .enabled),
            systemProxyMonitor: any SystemProxyMonitor = MockSystemProxyMonitor(),
            trafficLedgerStore: any TrafficLedgerStore = MockTrafficLedgerStore(),
            openLogsFolder: @escaping @MainActor () -> Void = {},
            geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
            copyToPasteboard: @escaping @MainActor (String) -> Void = { _ in }
        ) -> Self {
            Self(
                platform: platform,
                subscriptionStore: subscriptionStore,
                subscriptionUpdater: subscriptionUpdater,
                coreProcess: coreProcess,
                helperClient: helperClient,
                systemProxyMonitor: systemProxyMonitor,
                trafficLedgerStore: trafficLedgerStore,
                openLogsFolder: openLogsFolder,
                geoUpdatedAt: geoUpdatedAt,
                copyToPasteboard: copyToPasteboard
            )
        }
    #endif
}
