import DesignSystem
import Foundation
import Mihomo
import OSLog
import Observation
import Platform
import Profiles
import Runtime

/// Which flyout window is shown beside the main panel. Pushing a group's nodes stays
/// inside the `.groups` flyout window.
public enum FlyoutKind: Equatable, Hashable, Sendable {
    case subscriptions
    case groups
    case global
    case core
    case issues
}

/// The active second-level flyout route shown beside the main panel.
public enum Flyout: Equatable, Hashable, Sendable {
    case subscriptions
    case groups(selectedGroup: String?)
    case global
    case core
    case issues

    /// The flyout window kind that hosts this route.
    public var kind: FlyoutKind {
        switch self {
        case .subscriptions: .subscriptions
        case .groups: .groups
        case .global: .global
        case .core: .core
        case .issues: .issues
        }
    }

    /// Whether this route is pushed inside an existing flyout window.
    public var isPushedLevel: Bool {
        if case .groups(let selectedGroup) = self {
            return selectedGroup != nil
        }
        return false
    }
}

/// Stable identifiers for keyboard-navigable rows in the main panel and flyouts.
public enum PanelRowID {
    public static let issues = "main.issues"
    public static let outboundMode = "main.outboundMode"
    public static let subscriptions = "main.subscriptions"
    public static let subscriptionEmptyImport = "main.subscriptions.importClipboard"
    public static let groups = "main.groups"
    public static let globalNode = "main.globalNode"
    public static let copyProxyCommand = "main.copyProxyCommand"
    public static let core = "main.core"
    public static let checkForUpdates = "main.checkForUpdates"
    public static let settings = "main.settings"
    public static let quit = "main.quit"

    private static let subscriptionItemPrefix = "flyout.subscriptions.item."
    public static let subscriptionUpdateAll = "flyout.subscriptions.updateAll"
    public static let subscriptionImportClipboard = "flyout.subscriptions.importClipboard"
    public static let subscriptionManage = "flyout.subscriptions.manage"

    public static let groupPrefix = "flyout.groups.group."
    public static let nodePrefix = "flyout.groups.node."
    public static let nodeHeaderUnpin = "flyout.nodes.unpin"
    public static let nodeHeaderSort = "flyout.nodes.sort"
    public static let nodeHeaderTestAll = "flyout.nodes.testAll"
    public static let issuePrefix = "flyout.issues.item."

    public static func subscriptionItem(_ id: String) -> String {
        "\(subscriptionItemPrefix)\(id)"
    }

    public static func subscriptionID(fromItemRowID rowID: String) -> String? {
        guard rowID.hasPrefix(subscriptionItemPrefix) else { return nil }
        return String(rowID.dropFirst(subscriptionItemPrefix.count))
    }

    public static func issue(_ id: String) -> String { issuePrefix + id }

    public static func issueID(fromRowID rowID: String) -> String? {
        guard rowID.hasPrefix(issuePrefix) else { return nil }
        return String(rowID.dropFirst(issuePrefix.count))
    }

    public static let coreCloseConnections = "flyout.core.closeConnections"
    public static let coreRestart = "flyout.core.restart"
    public static let coreUpdateGeo = "flyout.core.updateGeo"
    public static let coreUpdateRuleProviders = "flyout.core.updateRuleProviders"
    public static let coreUpdateProxyProviders = "flyout.core.updateProxyProviders"
    public static let coreClearDNSCache = "flyout.core.clearDNSCache"
    public static let coreClearFakeIPCache = "flyout.core.clearFakeIPCache"
    public static let coreOpenLogs = "flyout.core.openLogs"

    public static func group(_ name: String) -> String { groupPrefix + name }
    public static func node(_ name: String) -> String { nodePrefix + name }
}

/// Status of a single-step core maintenance action (`Close All Connections`, `Update GEO Database`, cache flush).
public enum CoreActionStatus: Equatable, Sendable {
    case idle
    case running
    case confirmed
    case failed(tooltip: String)
}

/// Status of updating HTTP rule or proxy providers concurrently.
public enum CoreProviderUpdateStatus: Equatable, Sendable {
    case idle
    case updating
    case failed(succeeded: Int, failed: Int, tooltip: String)
}

/// Coordinates the menu bar panel's open state, active flyout, keyboard navigation,
/// proxy group/node interaction via `CoreSession`, subscription actions, and core
/// maintenance actions backed by real `CoreState` and `MihomoClient`.
@Observable
public final class MenuBarModel {
    private struct RecordedLatency: Equatable {
        let latency: ProxyLatency
        let baselineHistory: [DelayPoint]
    }

    public private(set) var isPanelOpen = false
    public private(set) var activeFlyout: Flyout? {
        didSet {
            guard activeFlyout != oldValue else { return }
            memberQuery = ""
            switch oldValue {
            case .groups(let oldGroup) where oldGroup != nil:
                let staysOnSameGroup =
                    if case .groups(let newGroup) = activeFlyout { newGroup == oldGroup } else { false }
                if !staysOnSameGroup {
                    cancelRunningDelayTests()
                }
            case .global:
                cancelRunningDelayTests()
            default:
                break
            }
            if activeFlyout?.kind != .subscriptions {
                clipboardImportError = nil
            }
            if oldValue == .core {
                cancelCoreFlyoutWork()
            }
            syncKeyboardFlyoutState(focusFirst: pendingKeyboardFocusFirst)
            pendingKeyboardFocusFirst = false
            if activeFlyout == .core {
                prepareCoreFlyout()
            }
            onFlyoutChange?()
        }
    }

    /// Distance from the main panel's top edge to the row that opened `activeFlyout`.
    @ObservationIgnored public private(set) var flyoutAnchorOffset: CGFloat = 0

    /// Keyboard navigation state machine for the panel and active flyout.
    public let keyboard = PanelKeyboardNavigator()

    /// Optimistic outbound mode shown while an in-flight mode switch is pending.
    public private(set) var pendingOutboundMode: ProxyMode?

    /// Live filter text inside a pushed group's node list.
    public var memberQuery = ""

    /// Monotonic counter incremented when keyboard navigation requests focus in the active node search field.
    public private(set) var searchFocusRequestID: UInt64 = 0

    /// Whether the currently visible flyout shows the node search field.
    public var showsActiveNodeSearch: Bool {
        switch activeFlyout {
        case .groups(selectedGroup: .some(let groupName)):
            return showsSearch(inGroup: groupName)
        case .global:
            return totalMemberCount(ofGroup: Self.globalGroupName) > 0
        case .groups(selectedGroup: nil), .subscriptions, .core, .issues, nil:
            return false
        }
    }

    /// Requests keyboard focus in the active node list's search field (`⌘F`).
    @discardableResult
    public func requestSearchFocus() -> Bool {
        guard showsActiveNodeSearch else { return false }
        searchFocusRequestID &+= 1
        return true
    }

    /// Nodes currently running an individual or Test All delay measurement.
    public private(set) var testingNodes: Set<String> = []

    /// Whether a Test All run is currently executing.
    public private(set) var isTestingAll = false

    /// Subscription IDs with an update triggered from the menu bar currently in flight.
    public private(set) var pendingUpdatingSubscriptionIDs: Set<String> = []

    /// Whether an Update All triggered from the menu bar is currently in flight.
    public private(set) var isPendingUpdateAllSubscriptions = false

    /// Whether an Import from Clipboard triggered from the menu bar is currently in flight.
    public private(set) var isImportingFromClipboard = false

    /// Brief inline error shown when clipboard validation or import fails.
    public private(set) var clipboardImportError: String?

    /// Cached valid HTTPS URL read from clipboard when the panel opens (avoids polling
    /// `NSPasteboard` on every arrow keystroke).
    private var cachedClipboardSubscriptionURL: URL?

    private var clockTick: UInt64 = 0

    /// Whether `Copy Terminal Proxy Command` is showing its temporary `"Copied"` confirmation.
    public private(set) var isProxyCommandCopied = false

    /// HTTP rule providers discovered on the running core when `.core` flyout opens.
    public private(set) var httpRuleProviders: [RuleProvider] = []

    /// HTTP proxy providers discovered on the running core when `.core` flyout opens.
    public private(set) var httpProxyProviders: [ProxyProvider] = []

    /// Most recent modification date of GEO database files, or `now` after a manual GEO update.
    public private(set) var geoUpdatedAt: Date?

    /// Oldest non-zero `updatedAt` among `httpRuleProviders`, or `now` after all succeed.
    public private(set) var ruleProvidersUpdatedAt: Date?

    /// Oldest non-zero `updatedAt` among `httpProxyProviders`, or `now` after all succeed.
    public private(set) var proxyProvidersUpdatedAt: Date?

    public private(set) var closeConnectionsStatus: CoreActionStatus = .idle
    public private(set) var geoUpdateStatus: CoreActionStatus = .idle
    public private(set) var ruleProvidersUpdateStatus: CoreProviderUpdateStatus = .idle
    public private(set) var proxyProvidersUpdateStatus: CoreProviderUpdateStatus = .idle
    public private(set) var dnsCacheStatus: CoreActionStatus = .idle
    public private(set) var fakeIPCacheStatus: CoreActionStatus = .idle

    public let languageIdentifier: String

    @ObservationIgnored private let session: CoreSession?
    @ObservationIgnored private let trafficLedger: TrafficLedger?
    @ObservationIgnored private let preferences: (any PreferencesStore)?
    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let coreClientProvider: @MainActor () -> (any MihomoClient)?
    @ObservationIgnored private let preferredModeProvider: @MainActor () -> ProxyMode
    @ObservationIgnored private let delayTestURL: String
    @ObservationIgnored private let delayTestTimeout: Duration
    @ObservationIgnored private let maxDelayTestConcurrency: Int
    @ObservationIgnored private let subscriptionsProvider: @MainActor () -> [Subscription]
    @ObservationIgnored private let subscriptionsLoadErrorProvider: @MainActor () -> String?
    @ObservationIgnored private let activeSubscriptionIDProvider: @MainActor () -> String?
    @ObservationIgnored private let updatingSubscriptionIDsProvider: @MainActor () -> Set<String>
    @ObservationIgnored private let isUpdatingAllSubscriptionsProvider: @MainActor () -> Bool
    @ObservationIgnored private let configuredMixedPortProvider: @MainActor () -> UInt16
    @ObservationIgnored private let availableUpdateVersionProvider: @MainActor () -> String?
    @ObservationIgnored private let canCheckForUpdatesProvider: @MainActor () -> Bool
    @ObservationIgnored private let geoUpdatedAtProvider: @MainActor () -> Date?
    @ObservationIgnored private let isSystemProxyOnProvider: @MainActor () -> Bool
    @ObservationIgnored private let isSystemProxyBusyProvider: @MainActor () -> Bool
    @ObservationIgnored private let isTUNOnProvider: @MainActor () -> Bool
    @ObservationIgnored private let isTUNBusyProvider: @MainActor () -> Bool
    @ObservationIgnored private let takeoverNoticeProvider: @MainActor () -> TakeoverNotice?
    @ObservationIgnored private let copyToPasteboard: @MainActor (String) -> Void
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let nowProvider: @MainActor () -> Date
    @ObservationIgnored private let clipboardTextProvider: @MainActor () -> String?
    @ObservationIgnored public var onToggleSystemProxy: (@MainActor (Bool) async -> Void)?
    @ObservationIgnored public var onToggleTUN: (@MainActor (Bool) async -> Void)?
    @ObservationIgnored public var onOpenLoginItemsSettings: (@MainActor () async -> Void)?
    @ObservationIgnored public var onDismissTakeoverNotice: (@MainActor () -> Void)?
    @ObservationIgnored public var onSelectMode: (@MainActor (ProxyMode) async -> Void)?
    @ObservationIgnored public var onSelectSubscription: (@MainActor (String) -> Void)?
    @ObservationIgnored public var onUpdateSubscription: (@MainActor (String) async -> Void)?
    @ObservationIgnored public var onUpdateAllSubscriptions: (@MainActor () async -> Void)?
    @ObservationIgnored public var onImportSubscriptionFromClipboard: (@MainActor (String?) async -> String?)?
    @ObservationIgnored public var onRestartCore: (@MainActor () -> Void)?
    @ObservationIgnored public var onCheckForUpdates: (@MainActor () -> Void)?
    @ObservationIgnored public var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored public var onOpenSettings: (@MainActor () -> Void)?
    @ObservationIgnored public var onOpenLogsFolder: (@MainActor () -> Void)?
    @ObservationIgnored public var onUpdateGeoData: (@MainActor () async throws(MihomoError) -> Void)?
    @ObservationIgnored public var onQuit: (@MainActor () -> Void)?
    @ObservationIgnored public var onPanelOpenChange: (@MainActor (Bool) -> Void)?

    /// Controller hooks so `MenuBarController` stays synchronized without overwriting
    /// caller-provided callbacks like `onPanelOpenChange`.
    @ObservationIgnored package var onFlyoutChange: (@MainActor () -> Void)?
    @ObservationIgnored package var onFlyoutLayoutChange: (@MainActor () -> Void)?
    @ObservationIgnored package var onDismissRequested: (@MainActor () -> Void)?

    private var fallbackNodeOrder: NodeOrder = .subscription
    private var fallbackChartStyle: HeroChartStyle = .curve
    private var testedLatencies: [String: RecordedLatency] = [:]
    private var latenciesBeforeTests: [String: ProxyLatency]?

    @ObservationIgnored private var flyoutClosedByClick: Flyout?
    @ObservationIgnored private var rowAnchors: [String: CGFloat] = [:]
    @ObservationIgnored private var pendingKeyboardFocusFirst = false
    @ObservationIgnored private var modeRequestTask: Task<Void, Never>?
    @ObservationIgnored private var modeRequestGeneration: UInt64 = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var testAllTask: Task<Void, Never>?
    @ObservationIgnored private var testAllGeneration: UInt64 = 0
    @ObservationIgnored private var singleTestTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var singleTestGenerations: [String: UInt64] = [:]
    @ObservationIgnored private var copyConfirmTask: Task<Void, Never>?
    @ObservationIgnored private var copyConfirmGeneration: UInt64 = 0
    @ObservationIgnored private var coreLoadTask: Task<Void, Never>?
    @ObservationIgnored private var coreLoadGeneration: UInt64 = 0
    @ObservationIgnored private var closeConnectionsTask: Task<Void, Never>?
    @ObservationIgnored private var closeConnectionsGeneration: UInt64 = 0
    @ObservationIgnored private var geoUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var geoUpdateGeneration: UInt64 = 0
    @ObservationIgnored private var ruleProvidersTask: Task<Void, Never>?
    @ObservationIgnored private var ruleProvidersGeneration: UInt64 = 0
    @ObservationIgnored private var proxyProvidersTask: Task<Void, Never>?
    @ObservationIgnored private var proxyProvidersGeneration: UInt64 = 0
    @ObservationIgnored private var dnsCacheTask: Task<Void, Never>?
    @ObservationIgnored private var dnsCacheGeneration: UInt64 = 0
    @ObservationIgnored private var fakeIPCacheTask: Task<Void, Never>?
    @ObservationIgnored private var fakeIPCacheGeneration: UInt64 = 0

    public static let globalGroupName = "GLOBAL"
    public static let heroStreamConsumerID = "menuBar.hero"
    public static let defaultDelayTestURL = "https://www.gstatic.com/generate_204"
    public static let defaultDelayTestTimeout: Duration = .seconds(5)
    public static let defaultMaxDelayTestConcurrency = 6

    public init(
        session: CoreSession? = nil,
        trafficLedger: TrafficLedger? = nil,
        preferences: (any PreferencesStore)? = nil,
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        coreClient: @escaping @MainActor () -> (any MihomoClient)? = { nil },
        outboundMode: @escaping @MainActor () -> ProxyMode = { .rule },
        delayTestURL: String = MenuBarModel.defaultDelayTestURL,
        delayTestTimeout: Duration = MenuBarModel.defaultDelayTestTimeout,
        maxDelayTestConcurrency: Int = MenuBarModel.defaultMaxDelayTestConcurrency,
        subscriptions: @escaping @MainActor () -> [Subscription] = { [] },
        subscriptionsLoadError: @escaping @MainActor () -> String? = { nil },
        activeSubscriptionID: @escaping @MainActor () -> String? = { nil },
        updatingSubscriptionIDs: @escaping @MainActor () -> Set<String> = { [] },
        isUpdatingAllSubscriptions: @escaping @MainActor () -> Bool = { false },
        configuredMixedPort: @escaping @MainActor () -> UInt16 = { 7890 },
        availableUpdateVersion: @escaping @MainActor () -> String? = { nil },
        canCheckForUpdates: @escaping @MainActor () -> Bool = { true },
        geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
        isSystemProxyOn: @escaping @MainActor () -> Bool = { false },
        isSystemProxyBusy: @escaping @MainActor () -> Bool = { false },
        isTUNOn: @escaping @MainActor () -> Bool = { false },
        isTUNBusy: @escaping @MainActor () -> Bool = { false },
        takeoverNotice: @escaping @MainActor () -> TakeoverNotice? = { nil },
        copyToPasteboard: @escaping @MainActor (String) -> Void = { _ in },
        clock: any Clock<Duration>,
        now: @escaping @MainActor () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
        clipboardText: @escaping @MainActor () -> String? = { nil },
        languageIdentifier: String = Bundle.main.preferredLocalizations.first ?? "en",
        onToggleSystemProxy: (@MainActor (Bool) async -> Void)? = nil,
        onToggleTUN: (@MainActor (Bool) async -> Void)? = nil,
        onOpenLoginItemsSettings: (@MainActor () async -> Void)? = nil,
        onDismissTakeoverNotice: (@MainActor () -> Void)? = nil,
        onSelectMode: (@MainActor (ProxyMode) async -> Void)? = nil,
        onSelectSubscription: (@MainActor (String) -> Void)? = nil,
        onUpdateSubscription: (@MainActor (String) async -> Void)? = nil,
        onUpdateAllSubscriptions: (@MainActor () async -> Void)? = nil,
        onImportSubscriptionFromClipboard: (@MainActor (String?) async -> String?)? = nil,
        onRestartCore: (@MainActor () -> Void)? = nil,
        onCheckForUpdates: (@MainActor () -> Void)? = nil,
        onOpenMainWindow: (@MainActor () -> Void)? = nil,
        onOpenSettings: (@MainActor () -> Void)? = nil,
        onOpenLogsFolder: (@MainActor () -> Void)? = nil,
        onQuit: (@MainActor () -> Void)? = nil,
        onPanelOpenChange: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.session = session
        self.trafficLedger = trafficLedger
        self.preferences = preferences
        self.coreStateProvider = coreState
        self.coreClientProvider = coreClient
        self.preferredModeProvider = outboundMode
        self.delayTestURL = delayTestURL
        self.delayTestTimeout = delayTestTimeout
        self.maxDelayTestConcurrency = max(1, maxDelayTestConcurrency)
        self.subscriptionsProvider = subscriptions
        self.subscriptionsLoadErrorProvider = subscriptionsLoadError
        self.activeSubscriptionIDProvider = activeSubscriptionID
        self.updatingSubscriptionIDsProvider = updatingSubscriptionIDs
        self.isUpdatingAllSubscriptionsProvider = isUpdatingAllSubscriptions
        self.configuredMixedPortProvider = configuredMixedPort
        self.availableUpdateVersionProvider = availableUpdateVersion
        self.canCheckForUpdatesProvider = canCheckForUpdates
        self.geoUpdatedAtProvider = geoUpdatedAt
        self.isSystemProxyOnProvider = isSystemProxyOn
        self.isSystemProxyBusyProvider = isSystemProxyBusy
        self.isTUNOnProvider = isTUNOn
        self.isTUNBusyProvider = isTUNBusy
        self.takeoverNoticeProvider = takeoverNotice
        self.copyToPasteboard = copyToPasteboard
        self.clock = clock
        self.nowProvider = now
        self.clipboardTextProvider = clipboardText
        self.languageIdentifier = languageIdentifier
        self.onToggleSystemProxy = onToggleSystemProxy
        self.onToggleTUN = onToggleTUN
        self.onOpenLoginItemsSettings = onOpenLoginItemsSettings
        self.onDismissTakeoverNotice = onDismissTakeoverNotice
        self.onSelectMode = onSelectMode
        self.onSelectSubscription = onSelectSubscription
        self.onUpdateSubscription = onUpdateSubscription
        self.onUpdateAllSubscriptions = onUpdateAllSubscriptions
        self.onImportSubscriptionFromClipboard = onImportSubscriptionFromClipboard
        self.onRestartCore = onRestartCore
        self.onCheckForUpdates = onCheckForUpdates
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onOpenLogsFolder = onOpenLogsFolder
        self.onQuit = onQuit
        self.onPanelOpenChange = onPanelOpenChange
        self.cachedClipboardSubscriptionURL = SubscriptionFormatting.validateHTTPSURL(clipboardText())
        keyboard.setMainRows(currentMainPanelRows())
        observeModeAndCoreState()
        if session != nil {
            observeSessionState()
            observeHeroStreamDemands()
        }
    }

    #if DEBUG
        /// Debug/test convenience initializer defaulting to `PassiveClock` and a fixed date so
        /// unit tests and `#Preview` never touch the system wall clock.
        public convenience init(
            session: CoreSession? = nil,
            trafficLedger: TrafficLedger? = nil,
            preferences: (any PreferencesStore)? = nil,
            coreState: @escaping @MainActor () -> CoreState = { .stopped },
            coreClient: @escaping @MainActor () -> (any MihomoClient)? = { nil },
            outboundMode: @escaping @MainActor () -> ProxyMode = { .rule },
            delayTestURL: String = MenuBarModel.defaultDelayTestURL,
            delayTestTimeout: Duration = MenuBarModel.defaultDelayTestTimeout,
            maxDelayTestConcurrency: Int = MenuBarModel.defaultMaxDelayTestConcurrency,
            subscriptions: @escaping @MainActor () -> [Subscription] = { [] },
            subscriptionsLoadError: @escaping @MainActor () -> String? = { nil },
            activeSubscriptionID: @escaping @MainActor () -> String? = { nil },
            updatingSubscriptionIDs: @escaping @MainActor () -> Set<String> = { [] },
            isUpdatingAllSubscriptions: @escaping @MainActor () -> Bool = { false },
            configuredMixedPort: @escaping @MainActor () -> UInt16 = { 7890 },
            availableUpdateVersion: @escaping @MainActor () -> String? = { nil },
            canCheckForUpdates: @escaping @MainActor () -> Bool = { true },
            geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
            isSystemProxyOn: @escaping @MainActor () -> Bool = { false },
            isSystemProxyBusy: @escaping @MainActor () -> Bool = { false },
            isTUNOn: @escaping @MainActor () -> Bool = { false },
            isTUNBusy: @escaping @MainActor () -> Bool = { false },
            takeoverNotice: @escaping @MainActor () -> TakeoverNotice? = { nil },
            copyToPasteboard: @escaping @MainActor (String) -> Void = { _ in },
            now: @escaping @MainActor () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
            clipboardText: @escaping @MainActor () -> String? = { nil },
            languageIdentifier: String = Bundle.main.preferredLocalizations.first ?? "en",
            onToggleSystemProxy: (@MainActor (Bool) async -> Void)? = nil,
            onToggleTUN: (@MainActor (Bool) async -> Void)? = nil,
            onOpenLoginItemsSettings: (@MainActor () async -> Void)? = nil,
            onDismissTakeoverNotice: (@MainActor () -> Void)? = nil,
            onSelectMode: (@MainActor (ProxyMode) async -> Void)? = nil,
            onSelectSubscription: (@MainActor (String) -> Void)? = nil,
            onUpdateSubscription: (@MainActor (String) async -> Void)? = nil,
            onUpdateAllSubscriptions: (@MainActor () async -> Void)? = nil,
            onImportSubscriptionFromClipboard: (@MainActor (String?) async -> String?)? = nil,
            onRestartCore: (@MainActor () -> Void)? = nil,
            onCheckForUpdates: (@MainActor () -> Void)? = nil,
            onOpenMainWindow: (@MainActor () -> Void)? = nil,
            onOpenSettings: (@MainActor () -> Void)? = nil,
            onOpenLogsFolder: (@MainActor () -> Void)? = nil,
            onQuit: (@MainActor () -> Void)? = nil,
            onPanelOpenChange: (@MainActor (Bool) -> Void)? = nil
        ) {
            self.init(
                session: session,
                trafficLedger: trafficLedger,
                preferences: preferences,
                coreState: coreState,
                coreClient: coreClient,
                outboundMode: outboundMode,
                delayTestURL: delayTestURL,
                delayTestTimeout: delayTestTimeout,
                maxDelayTestConcurrency: maxDelayTestConcurrency,
                subscriptions: subscriptions,
                subscriptionsLoadError: subscriptionsLoadError,
                activeSubscriptionID: activeSubscriptionID,
                updatingSubscriptionIDs: updatingSubscriptionIDs,
                isUpdatingAllSubscriptions: isUpdatingAllSubscriptions,
                configuredMixedPort: configuredMixedPort,
                availableUpdateVersion: availableUpdateVersion,
                canCheckForUpdates: canCheckForUpdates,
                geoUpdatedAt: geoUpdatedAt,
                isSystemProxyOn: isSystemProxyOn,
                isSystemProxyBusy: isSystemProxyBusy,
                isTUNOn: isTUNOn,
                isTUNBusy: isTUNBusy,
                takeoverNotice: takeoverNotice,
                copyToPasteboard: copyToPasteboard,
                clock: PassiveClock(),
                now: now,
                clipboardText: clipboardText,
                languageIdentifier: languageIdentifier,
                onToggleSystemProxy: onToggleSystemProxy,
                onToggleTUN: onToggleTUN,
                onOpenLoginItemsSettings: onOpenLoginItemsSettings,
                onDismissTakeoverNotice: onDismissTakeoverNotice,
                onSelectMode: onSelectMode,
                onSelectSubscription: onSelectSubscription,
                onUpdateSubscription: onUpdateSubscription,
                onUpdateAllSubscriptions: onUpdateAllSubscriptions,
                onImportSubscriptionFromClipboard: onImportSubscriptionFromClipboard,
                onRestartCore: onRestartCore,
                onCheckForUpdates: onCheckForUpdates,
                onOpenMainWindow: onOpenMainWindow,
                onOpenSettings: onOpenSettings,
                onOpenLogsFolder: onOpenLogsFolder,
                onQuit: onQuit,
                onPanelOpenChange: onPanelOpenChange
            )
        }
    #endif

    /// Live state of the managed mihomo core.
    public var coreState: CoreState {
        coreStateProvider()
    }

    /// Whether the core is currently running.
    public var isCoreRunning: Bool {
        if case .running = coreState { return true }
        return false
    }

    /// Whether System Proxy traffic takeover is currently active.
    public var isSystemProxyOn: Bool {
        isSystemProxyOnProvider()
    }

    /// Whether a System Proxy transition is currently in flight.
    public var isSystemProxyBusy: Bool {
        isSystemProxyBusyProvider()
    }

    /// Whether TUN Mode traffic takeover is currently active.
    public var isTUNOn: Bool {
        isTUNOnProvider()
    }

    /// Whether a TUN Mode transition is currently in flight.
    public var isTUNBusy: Bool {
        isTUNBusyProvider()
    }

    /// Inline notice for helper approval or takeover failures, if any.
    public var takeoverNotice: TakeoverNotice? {
        takeoverNoticeProvider()
    }

    /// Whether Mew is actively taking over system traffic via System Proxy or TUN Mode.
    public var isTakingOverTraffic: Bool {
        isSystemProxyOn || isTUNOn
    }

    /// Requests toggling System Proxy on or off.
    public func setSystemProxyEnabled(_ enabled: Bool) {
        guard let onToggleSystemProxy else { return }
        Task { @MainActor in
            await onToggleSystemProxy(enabled)
        }
    }

    /// Requests toggling TUN Mode on or off.
    public func setTUNEnabled(_ enabled: Bool) {
        guard let onToggleTUN else { return }
        Task { @MainActor in
            await onToggleTUN(enabled)
        }
    }

    /// Opens System Settings › Login Items, dismissing the panel unless Mew is actively
    /// waiting for Login Items approval in place.
    public func requestOpenLoginItemsSettings() {
        if takeoverNotice != .awaitingHelperApproval {
            dismissPanel()
        }
        guard let onOpenLoginItemsSettings else { return }
        Task { @MainActor in
            await onOpenLoginItemsSettings()
        }
    }

    /// Dismisses the current inline takeover notice.
    public func dismissTakeoverNotice() {
        onDismissTakeoverNotice?()
    }

    /// Whether the running core's DNS configuration uses `fake-ip`.
    public var usesFakeIP: Bool {
        if case .running(let info) = coreState {
            return info.usesFakeIP
        }
        return false
    }

    /// Active or configured mixed proxy port used for terminal proxy commands.
    public var activeMixedPort: UInt16 {
        switch coreState {
        case .running(let info): info.ports.mixed
        case .starting(_, let ports): ports.mixed
        case .stopped, .failed: configuredMixedPortProvider()
        }
    }

    /// Shell export command built from `activeMixedPort`.
    public var terminalProxyCommand: String {
        TerminalProxyCommand.command(mixedPort: activeMixedPort)
    }

    /// Available app update version reported by `UpdaterService`, if any.
    public var availableUpdateVersion: String? {
        availableUpdateVersionProvider()
    }

    /// Whether "Check for Updates…" is currently enabled.
    public var canCheckForUpdates: Bool {
        canCheckForUpdatesProvider()
    }

    /// Current timestamp from the injected `now` closure.
    public var currentDate: Date {
        nowProvider()
    }

    /// Active abnormal conditions ordered with `.blocking` before `.warning`.
    ///
    /// Subscription update failures, expiry, and low traffic remain exclusively on the
    /// Subscription row badge so the Hero status line stays free of duplicate alerts.
    public var issues: [CoreIssue] {
        var collected = CoreIssue.from(coreState: coreState)

        if subscriptionsLoadError != nil {
            collected.append(
                CoreIssue(
                    severity: .blocking,
                    source: .subscription,
                    kind: .subscriptionLoadFailed,
                    action: .openSubscriptions
                )
            )
        }

        if isCoreRunning, let groupName = activeGroupWithAllNodesTimedOut() {
            collected.append(
                CoreIssue(
                    severity: .warning,
                    source: .proxyGroup,
                    kind: .activeGroupAllTimedOut(groupName: groupName),
                    action: nil
                )
            )
        } else if isCoreRunning, let nodeName = selectedNodeWithLatestTestTimedOut() {
            collected.append(
                CoreIssue(
                    severity: .warning,
                    source: .proxyGroup,
                    kind: .selectedNodeTimedOut(nodeName: nodeName),
                    action: nil
                )
            )
        }

        return CoreIssue.sorted(collected)
    }

    /// Whether any active issue is `.blocking` (used to drive the menu bar error icon).
    ///
    /// Reads only the blocking-capable inputs (`coreState` and `subscriptionsLoadError`) so
    /// status-icon observation never subscribes to proxy-group or latency updates.
    public var hasBlockingIssue: Bool {
        if case .failed = coreState { return true }
        return subscriptionsLoadError != nil
    }

    /// Whether activating the Hero status-line issues row opens `Flyout.issues` rather than
    /// invoking a single issue's inline action directly.
    var opensIssuesFlyout: Bool {
        let active = issues
        guard !active.isEmpty else { return false }
        if case .stopped = coreState { return true }
        return active.count > 1
    }

    /// Executes an issue's remediation action from the Hero status line or issues flyout.
    public func performIssueAction(_ action: CoreIssue.Action) {
        switch action {
        case .openSettings:
            requestOpenSettings()
        case .openSubscriptions:
            requestOpenMainWindow()
        case .restartCore:
            if activeFlyout?.kind == .issues {
                closeFlyout()
            }
            onRestartCore?()
        }
    }

    private func activeGroupWithAllNodesTimedOut() -> String? {
        guard let targetGroup = primaryActiveProxyGroupName() else { return nil }
        let testableNodes = uniqueMembers(ofGroup: targetGroup).filter(isTestableNode)
        guard !testableNodes.isEmpty else { return nil }
        guard testableNodes.allSatisfy({ latency(of: $0) == .timeout }) else { return nil }
        return targetGroup
    }

    private func primaryActiveProxyGroupName() -> String? {
        switch outboundMode {
        case .direct:
            return nil
        case .global:
            return Self.globalGroupName
        case .rule:
            let preferredGroups =
                proxyGroups.filter { ProxyGroupKind(mihomoType: $0.type) == .select }
                + proxyGroups.filter { ProxyGroupKind(mihomoType: $0.type) != .select }
            guard let root = preferredGroups.first else { return nil }
            if uniqueMembers(ofGroup: root.name).contains(where: isTestableNode) {
                return root.name
            }
            for step in pickPath(of: root.name) where isGroup(step) {
                if uniqueMembers(ofGroup: step).contains(where: isTestableNode) {
                    return step
                }
            }
            return root.name
        }
    }

    private func selectedNodeWithLatestTestTimedOut() -> String? {
        guard let root = primaryActiveProxyGroupName() else { return nil }
        let path = pickPath(of: root)
        guard let nodeName = path.last,
            nodesByName[nodeName] != nil,
            isTestableNode(nodeName),
            latency(of: nodeName) == .timeout,
            let parent = group(named: path.dropLast().last ?? root),
            let kind = ProxyGroupKind(mihomoType: parent.type),
            kind == .select || (kind.canPin && parent.pinnedMember == nodeName),
            uniqueMembers(ofGroup: parent.name).contains(where: {
                $0 != nodeName && nodesByName[$0] != nil && isTestableNode($0)
            })
        else { return nil }
        return nodeName
    }

    /// Active outbound routing mode: optimistic selection or live `CoreRunningInfo.mode`
    /// while running, otherwise the caller-provided preferred mode.
    public var outboundMode: ProxyMode {
        if case .running(let info) = coreState {
            return pendingOutboundMode ?? info.mode
        }
        return preferredModeProvider()
    }

    /// Current subscriptions list from the shared store.
    public var subscriptions: [Subscription] {
        subscriptionsProvider()
    }

    /// Store read error message when subscriptions could not be loaded (never collapsed to empty).
    public var subscriptionsLoadError: String? {
        subscriptionsLoadErrorProvider()
    }

    /// Currently active subscription ID, or nil when none is active.
    public var activeSubscriptionID: String? {
        guard let id = activeSubscriptionIDProvider(), !id.isEmpty else { return nil }
        return id
    }

    /// Currently active subscription matching `activeSubscriptionID`, if present.
    public var activeSubscription: Subscription? {
        guard let activeID = activeSubscriptionID else { return nil }
        return subscriptions.first { $0.id == activeID }
    }

    /// IDs of subscriptions currently updating (either from the shared model or triggered here).
    public var updatingSubscriptionIDs: Set<String> {
        updatingSubscriptionIDsProvider().union(pendingUpdatingSubscriptionIDs)
    }

    /// Whether an update-all operation is currently running.
    public var isUpdatingAllSubscriptions: Bool {
        isUpdatingAllSubscriptionsProvider() || isPendingUpdateAllSubscriptions
    }

    /// Current wall-clock time from the injected clock/provider.
    public var now: Date {
        _ = clockTick
        return nowProvider()
    }

    /// Valid HTTPS URL cached from the clipboard when the panel opened, if any.
    public var clipboardSubscriptionURL: URL? {
        cachedClipboardSubscriptionURL
    }

    /// Optimistically selects `mode` and forwards the request to `onSelectMode`, snapping
    /// back to the live core mode if the request fails or leaves the core unchanged.
    public func selectMode(_ mode: ProxyMode) {
        guard isCoreRunning, mode != outboundMode else { return }
        if let kind = activeFlyout?.kind, !isFlyoutKindCompatible(kind, with: mode) {
            activeFlyout = nil
        }
        pendingOutboundMode = mode
        keyboard.setMainRows(currentMainPanelRows())
        modeRequestGeneration &+= 1
        let myGeneration = modeRequestGeneration
        modeRequestTask?.cancel()
        modeRequestTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.modeRequestGeneration == myGeneration {
                    self.pendingOutboundMode = nil
                    self.modeRequestTask = nil
                    self.reconcileModeAndCoreState()
                }
            }
            await self?.onSelectMode?(mode)
        }
    }

    /// Switches the active subscription immediately while keeping the flyout open.
    public func selectSubscription(_ id: String) {
        guard subscriptions.contains(where: { $0.id == id }) else { return }
        onSelectSubscription?(id)
    }

    /// Triggers updating a single subscription while keeping the flyout open.
    public func updateSubscription(_ id: String) {
        guard !updatingSubscriptionIDs.contains(id) else { return }
        pendingUpdatingSubscriptionIDs.insert(id)
        Task { @MainActor [weak self] in
            defer { self?.pendingUpdatingSubscriptionIDs.remove(id) }
            await self?.onUpdateSubscription?(id)
        }
    }

    /// Triggers updating all subscriptions while keeping the flyout open so spinners show progress.
    public func updateAllSubscriptions() {
        guard !isUpdatingAllSubscriptions, !subscriptions.isEmpty else { return }
        isPendingUpdateAllSubscriptions = true
        Task { @MainActor [weak self] in
            await self?.onUpdateAllSubscriptions?()
            guard let self else { return }
            self.isPendingUpdateAllSubscriptions = false
            self.syncKeyboardRowsIfOpen()
        }
    }

    /// Reads the clipboard text via the injected closure and triggers immediate import.
    public func importSubscriptionFromClipboard() {
        guard !isImportingFromClipboard else { return }
        clipboardImportError = nil
        let rawText = clipboardTextProvider()
        cachedClipboardSubscriptionURL = SubscriptionFormatting.validateHTTPSURL(rawText)
        if let handler = onImportSubscriptionFromClipboard {
            isImportingFromClipboard = true
            Task { @MainActor [weak self] in
                let error = await handler(rawText)
                guard let self else { return }
                self.isImportingFromClipboard = false
                if let error {
                    self.clipboardImportError = error
                } else if self.activeFlyout?.kind == .subscriptions {
                    self.notifySubscriptionsFlyoutLayoutChanged()
                } else {
                    self.syncKeyboardRowsIfOpen()
                }
            }
        } else if cachedClipboardSubscriptionURL == nil {
            clipboardImportError = String(
                localized: "The clipboard does not contain a valid HTTPS URL.",
                bundle: .module
            )
        }
    }

    /// Human-readable active profile name from `coreState`, if available.
    public var activeProfileSummary: CoreProfileSummary? {
        switch coreState {
        case .running(let info): info.profile
        case .starting(let profile, _): profile
        case .stopped, .failed: nil
        }
    }

    // MARK: Preferences

    /// Persisted node sort order below the hairline in a group's node list.
    public var nodeOrder: NodeOrder {
        get { preferences?[.nodeOrder] ?? fallbackNodeOrder }
        set {
            if let preferences {
                preferences[.nodeOrder] = newValue
            } else {
                fallbackNodeOrder = newValue
            }
        }
    }

    /// Member count threshold at or above which the search field is shown in a group's node list.
    public var nodeSearchThreshold: Int {
        max(0, preferences?[.nodeSearchThreshold] ?? PreferenceKey<Int>.nodeSearchThreshold.defaultValue)
    }

    /// Cycles the node sort order (`subscription` -> `latency` -> `name`).
    public func cycleNodeOrder() {
        nodeOrder = nodeOrder.next
    }

    /// Persisted Hero chart style (defaults to `.curve`).
    public var chartStyle: HeroChartStyle {
        get {
            guard let preferences else { return fallbackChartStyle }
            return HeroChartStyle(rawValue: preferences[.heroChartStyle]) ?? .curve
        }
        set {
            if let preferences {
                preferences[.heroChartStyle] = newValue.rawValue
            } else {
                fallbackChartStyle = newValue
            }
        }
    }

    // MARK: Hero live traffic & exits

    /// Ordered throughput samples (oldest to newest, max 72) for the Hero chart.
    public var trafficSamples: [TrafficSample] {
        session?.trafficHistory.samples ?? []
    }

    /// Most recent live upload/download throughput sample.
    public var currentTraffic: TrafficSample {
        session?.currentTraffic ?? .zero
    }

    /// Active exits ranked by traffic share over the smoothing window, or empty when idle.
    public var activeExitShares: [ExitShare] {
        guard let session, !session.isTrafficIdle else { return [] }
        return session.exitShares
    }

    /// Today's real upload and download byte totals from `TrafficLedger`.
    public var todayTraffic: TrafficBytes {
        trafficLedger?.today.total ?? .zero
    }

    /// Today's real per-exit byte totals from `TrafficLedger`.
    public var todayByExit: [String: TrafficBytes] {
        trafficLedger?.today.byExit ?? [:]
    }

    /// Standby exit node name when traffic is idle in the current outbound mode.
    public var standbyExitName: String? {
        switch outboundMode {
        case .direct:
            return ExitTraffic.direct
        case .global:
            return pickPath(of: "GLOBAL").last ?? nodesByName["GLOBAL"]?.now
        case .rule:
            if let topToday =
                todayByExit
                .filter({ $0.key != ExitTraffic.direct && $0.value.total > 0 })
                .max(by: { $0.value.total < $1.value.total })?.key
            {
                return topToday
            }
            let preferredGroups =
                proxyGroups.filter { ProxyGroupKind(mihomoType: $0.type) == .select }
                + proxyGroups.filter { ProxyGroupKind(mihomoType: $0.type) != .select }
            for group in preferredGroups {
                if let leaf = pickPath(of: group.name).last {
                    return leaf
                }
            }
            return nil
        }
    }

    // MARK: Proxy groups & nodes

    /// Currently selected proxy or group in `GLOBAL`, if available.
    public var globalSelection: String? {
        guard let now = group(named: Self.globalGroupName)?.now, !now.isEmpty else { return nil }
        return now
    }

    /// Measured latency for `globalSelection` (resolving sub-groups through their active pick).
    public var globalLatency: ProxyLatency? {
        guard let selection = globalSelection else { return nil }
        return latency(of: selection)
    }

    /// Ordered proxy groups from `CoreSession` (excluding `GLOBAL`).
    public var proxyGroups: [ProxyNode] {
        session?.proxyGroups ?? []
    }

    /// Full proxy/group lookup dictionary from `CoreSession`.
    public var nodesByName: [String: ProxyNode] {
        session?.nodesByName ?? [:]
    }

    /// Returns the group `ProxyNode` with `name`, if present.
    public func group(named name: String) -> ProxyNode? {
        if let node = nodesByName[name], node.isGroup {
            return node
        }
        return proxyGroups.first { $0.name == name }
    }

    /// Whether `name` refers to a proxy group.
    public func isGroup(_ name: String) -> Bool {
        nodesByName[name]?.isGroup == true
    }

    /// Whether `member` is a policy (built-in or referenced group) shown above the hairline.
    public func isPolicy(_ member: String) -> Bool {
        ProxyName.builtInPolicies.contains(member) || isGroup(member)
    }

    /// Whether `member` is a real proxy node eligible for individual delay testing.
    public func isTestableNode(_ member: String) -> Bool {
        !ProxyName.builtInPolicies.contains(member) && !isGroup(member)
    }

    /// Whether `member` is currently running a delay test.
    public func isTesting(_ member: String) -> Bool {
        testingNodes.contains(member)
    }

    /// Follows a group's `now` selection down through nested groups (cycle-safe) to the leaf pick.
    public func pickPath(of groupName: String) -> [String] {
        var path: [String] = []
        var currentName = groupName
        while let currentGroup = group(named: currentName),
            let next = currentGroup.activeMember,
            !path.contains(next),
            next != groupName
        {
            path.append(next)
            currentName = next
        }
        return path
    }

    /// Current measured latency for `member` (resolving sub-groups through their active pick).
    public func latency(of member: String) -> ProxyLatency? {
        let nodes = nodesByName
        guard session?.proxies != nil || !nodes.isEmpty else { return nil }
        if isGroup(member) {
            guard let leaf = pickPath(of: member).last else { return nil }
            return leafLatency(of: leaf, in: nodes)
        }
        return leafLatency(of: member, in: nodes)
    }

    private func leafLatency(of name: String, in nodes: [String: ProxyNode]) -> ProxyLatency? {
        let history = nodes[name]?.history ?? []
        if let recorded = testedLatencies[name], recorded.baselineHistory == history {
            return recorded.latency
        }
        return ProxyLatency.from(history: history)
    }

    private func sortLatency(of member: String) -> ProxyLatency? {
        if let frozen = latenciesBeforeTests {
            if isGroup(member), let leaf = pickPath(of: member).last {
                return frozen[leaf] ?? leafLatency(of: leaf, in: nodesByName)
            }
            return frozen[member] ?? leafLatency(of: member, in: nodesByName)
        }
        return latency(of: member)
    }

    /// Unique members of `groupName` in original configuration order.
    public func uniqueMembers(ofGroup groupName: String) -> [String] {
        guard let all = group(named: groupName)?.all else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(all.count)
        for member in all where seen.insert(member).inserted {
            result.append(member)
        }
        return result
    }

    /// Total number of members in `groupName` (before search filtering).
    public func totalMemberCount(ofGroup groupName: String) -> Int {
        uniqueMembers(ofGroup: groupName).count
    }

    /// Whether the search field should be shown for `groupName`.
    public func showsSearch(inGroup groupName: String) -> Bool {
        totalMemberCount(ofGroup: groupName) >= nodeSearchThreshold
    }

    /// Ordered, filtered members for `groupName`: referenced groups and built-ins first
    /// (in original group order), followed by regular nodes sorted according to `nodeOrder`.
    /// Per Q6=B, all regular nodes are kept verbatim without filtering info entries.
    public func listedMembers(ofGroup groupName: String) -> [String] {
        let query = memberQuery.trimmingCharacters(in: .whitespaces)
        let members = uniqueMembers(ofGroup: groupName)
        let filtered =
            query.isEmpty
            ? members
            : members.filter { ProxyName.matches($0, query: query) }
        let policies = filtered.filter(isPolicy)
        let nodes = filtered.filter { !isPolicy($0) }
        let sortedNodes = nodeOrder.sorted(nodes) { sortLatency(of: $0) }
        return policies + sortedNodes
    }

    /// Row index where the inset hairline sits between policies/groups and regular nodes,
    /// or `nil` when either section is empty.
    public func policyDividerIndex(in members: [String]) -> Int? {
        let count = members.prefix(while: isPolicy).count
        return (count > 0 && count < members.count) ? count : nil
    }

    /// Count of testable proxy nodes currently shown in `groupName` (respecting search filter).
    public func testableMemberCount(ofGroup groupName: String) -> Int {
        listedMembers(ofGroup: groupName).count(where: isTestableNode)
    }

    /// Selects `member` in `groupName` through `CoreSession`, or unpins `groupName`
    /// when clicking the node that is already pinned in an automatic group.
    public func selectMember(_ member: String, inGroup groupName: String) {
        guard isCoreRunning,
            let session,
            session.isAttached,
            let group = group(named: groupName),
            let kind = ProxyGroupKind(mihomoType: group.type),
            kind.acceptsPick,
            (group.all ?? []).contains(member)
        else {
            Log.menuBar.error("cannot select \(member, privacy: .private) in \(groupName, privacy: .private)")
            return
        }
        if kind.canPin, group.pinnedMember == member {
            unpinGroup(groupName)
            return
        }
        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            defer { self?.actionTask = nil }
            do throws(MihomoError) {
                try await session.select(member, in: groupName)
            } catch .cancelled {
                return
            } catch {
                Log.menuBar.error("selecting proxy failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Whether `groupName` is an automatic group currently pinned to a specific member.
    func isGroupPinned(_ groupName: String) -> Bool {
        guard let group = group(named: groupName),
            let kind = ProxyGroupKind(mihomoType: group.type)
        else { return false }
        return kind.canPin && group.pinnedMember != nil
    }

    /// Clears a pinned selection on `groupName` (`DELETE /proxies/{group}`) through `CoreSession`.
    public func unpinGroup(_ groupName: String) {
        guard isCoreRunning,
            let session,
            session.isAttached,
            let group = group(named: groupName),
            let kind = ProxyGroupKind(mihomoType: group.type),
            kind.canPin,
            group.pinnedMember != nil
        else {
            Log.menuBar.error("cannot unpin \(groupName, privacy: .private)")
            return
        }
        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            defer { self?.actionTask = nil }
            do throws(MihomoError) {
                try await session.unpin(group: groupName)
            } catch .cancelled {
                return
            } catch {
                Log.menuBar.error("unpinning group failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Tests the delay of a single proxy node through `CoreSession`.
    public func testNode(_ name: String) {
        guard isCoreRunning,
            let session,
            session.isAttached,
            isTestableNode(name),
            !testingNodes.contains(name)
        else {
            return
        }
        captureBaselineLatenciesIfNeeded()
        testingNodes.insert(name)
        let nextGeneration = (singleTestGenerations[name] ?? 0) &+ 1
        singleTestGenerations[name] = nextGeneration
        let url = delayTestURL
        let timeout = delayTestTimeout

        singleTestTasks[name]?.cancel()
        singleTestTasks[name] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.singleTestGenerations[name] == nextGeneration {
                    self.singleTestTasks.removeValue(forKey: name)
                    self.testingNodes.remove(name)
                    if self.testingNodes.isEmpty {
                        self.latenciesBeforeTests = nil
                    }
                }
            }
            await self.performSingleDelayTest(node: name, session: session, url: url, timeout: timeout)
        }
    }

    /// Tests all currently listed testable nodes in `groupName` individually with bounded
    /// concurrency, skipping built-ins and sub-groups and updating rows progressively.
    public func testAll(inGroup groupName: String) {
        guard !isTestingAll, isCoreRunning, let session, session.isAttached else { return }
        let targets = listedMembers(ofGroup: groupName).filter(isTestableNode)
        guard !targets.isEmpty else { return }

        cancelTestAll()
        // Cancel any overlapping individual node tests so Test All takes exclusive ownership
        // without issuing duplicate delay requests or clearing spinners early.
        for node in targets {
            if let task = singleTestTasks.removeValue(forKey: node) {
                singleTestGenerations[node] = (singleTestGenerations[node] ?? 0) &+ 1
                task.cancel()
                testingNodes.remove(node)
            }
        }
        captureBaselineLatenciesIfNeeded()
        testAllGeneration &+= 1
        let myGeneration = testAllGeneration
        isTestingAll = true
        testingNodes.formUnion(targets)

        let url = delayTestURL
        let timeout = delayTestTimeout
        let limit = maxDelayTestConcurrency

        let baselineHistories = Dictionary(
            uniqueKeysWithValues: targets.map { ($0, nodesByName[$0]?.history ?? []) }
        )

        testAllTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.testAllGeneration == myGeneration {
                    self.isTestingAll = false
                    self.testingNodes.subtract(targets)
                    if self.testingNodes.isEmpty {
                        self.latenciesBeforeTests = nil
                    }
                    self.testAllTask = nil
                }
            }

            await withTaskGroup(of: (node: String, outcome: ProxyLatency?).self) { taskGroup in
                var index = 0
                let initialCount = min(limit, targets.count)
                while index < initialCount {
                    let node = targets[index]
                    index += 1
                    taskGroup.addTask {
                        let outcome = await Self.measureDelay(
                            node: node, session: session, url: url, timeout: timeout)
                        return (node, outcome)
                    }
                }

                while let result = await taskGroup.next() {
                    guard !Task.isCancelled, self.testAllGeneration == myGeneration else {
                        taskGroup.cancelAll()
                        break
                    }
                    self.applyDelayResult(
                        result.outcome,
                        for: result.node,
                        baselineHistory: baselineHistories[result.node] ?? [],
                        session: session
                    )
                    self.testingNodes.remove(result.node)

                    if index < targets.count {
                        let node = targets[index]
                        index += 1
                        taskGroup.addTask {
                            let outcome = await Self.measureDelay(
                                node: node, session: session, url: url, timeout: timeout)
                            return (node, outcome)
                        }
                    }
                }
            }
        }
    }

    /// Cancels all running Test All and per-node delay tests.
    public func cancelRunningDelayTests() {
        cancelTestAll()
        for (name, task) in singleTestTasks {
            singleTestGenerations[name] = (singleTestGenerations[name] ?? 0) &+ 1
            task.cancel()
        }
        singleTestTasks.removeAll()
        testingNodes.removeAll()
        latenciesBeforeTests = nil
    }

    /// Triggers an immediate `/proxies` refresh through `CoreSession` if attached.
    public func refreshProxies() {
        guard isCoreRunning, let session, session.isAttached else { return }
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            defer { self?.refreshTask = nil }
            await session.refreshProxies()
        }
    }

    // MARK: Panel lifecycle

    /// Called when the panel opens.
    public func panelDidOpen() {
        clockTick &+= 1
        flyoutClosedByClick = nil
        clipboardImportError = nil
        cachedClipboardSubscriptionURL = SubscriptionFormatting.validateHTTPSURL(clipboardTextProvider())
        keyboard.setMainRows(currentMainPanelRows())
        if !isPanelOpen {
            isPanelOpen = true
            onPanelOpenChange?(true)
        }
        syncHeroStreamDemands()
        refreshProxies()
    }

    /// Called when the panel closes.
    public func panelDidClose() {
        flyoutClosedByClick = nil
        cancelRunningDelayTests()
        cancelCopyConfirmation()
        clipboardImportError = nil
        if activeFlyout != nil {
            activeFlyout = nil
        }
        keyboard.reset()
        if isPanelOpen {
            isPanelOpen = false
            onPanelOpenChange?(false)
        }
        syncHeroStreamDemands()
    }

    /// Requests dismissing the panel (closing any open flyout as well).
    public func dismissPanel() {
        guard isPanelOpen else { return }
        if let onDismissRequested {
            onDismissRequested()
        } else {
            panelDidClose()
        }
    }

    // MARK: Flyout routing

    /// Records a mouse click inside the main panel before the clicked control runs, closing
    /// any open flyout and preventing the clicked row from immediately reopening it.
    public func panelClickBegan() {
        flyoutClosedByClick = activeFlyout
        activeFlyout = nil
    }

    /// Toggles `flyout` at `anchorOffset` below the panel top.
    public func toggleFlyout(_ flyout: Flyout, anchorOffset: CGFloat) {
        defer { flyoutClosedByClick = nil }
        guard isPanelOpen else { return }
        guard flyoutClosedByClick?.kind != flyout.kind else { return }
        clockTick &+= 1
        flyoutAnchorOffset = anchorOffset
        activeFlyout = activeFlyout?.kind == flyout.kind ? nil : flyout
    }

    /// Opens `flyout` at `anchorOffset` below the panel top.
    public func openFlyout(_ flyout: Flyout, anchorOffset: CGFloat, focusFirst: Bool = false) {
        guard isPanelOpen else { return }
        if case .issues = flyout, issues.isEmpty { return }
        defer { pendingKeyboardFocusFirst = false }
        clockTick &+= 1
        flyoutClosedByClick = nil
        flyoutAnchorOffset = anchorOffset
        pendingKeyboardFocusFirst = focusFirst
        activeFlyout = flyout
    }

    /// Pushes `groupID` inside the active `.groups` flyout window.
    public func pushGroup(_ groupID: String, focusFirst: Bool = false) {
        guard isPanelOpen, activeFlyout?.kind == .groups else { return }
        defer { pendingKeyboardFocusFirst = false }
        pendingKeyboardFocusFirst = focusFirst
        activeFlyout = .groups(selectedGroup: groupID)
    }

    /// Pops from a pushed group's node list back to the groups list in the same window.
    public func popGroup() {
        guard case .groups(let selected) = activeFlyout, selected != nil else { return }
        activeFlyout = .groups(selectedGroup: nil)
    }

    /// Closes any open flyout. Returns whether one was open.
    @discardableResult
    public func closeFlyout() -> Bool {
        guard activeFlyout != nil else { return false }
        activeFlyout = nil
        return true
    }

    /// Steps back one level: pops a pushed group, or closes the active flyout.
    @discardableResult
    public func goBack() -> Bool {
        if case .groups(let selected) = activeFlyout, selected != nil {
            popGroup()
            return true
        }
        return closeFlyout()
    }

    /// Handles `Esc`: clears non-empty search -> pops a pushed flyout level -> closes the flyout -> closes the panel.
    /// Returns `true` if search, a flyout level, or a flyout was dismissed and the panel stays open,
    /// or `false` if the panel itself was closed.
    @discardableResult
    public func escape() -> Bool {
        switch activeFlyout {
        case .groups(let selected) where selected != nil && !memberQuery.isEmpty:
            memberQuery = ""
            return true
        case .global where !memberQuery.isEmpty:
            memberQuery = ""
            return true
        default:
            break
        }
        syncKeyboardRows()
        switch keyboard.escape() {
        case .popFlyoutLevel:
            popGroup()
            return true
        case .closeFlyout:
            closeFlyout()
            return true
        case .closePanel:
            dismissPanel()
            return false
        default:
            return false
        }
    }

    // MARK: Bottom menu & Core maintenance actions

    /// Copies the terminal proxy export command, displays `"Copied"` for 0.8 s, then dismisses the panel.
    public func copyTerminalProxyCommand() {
        guard !isProxyCommandCopied else { return }
        copyToPasteboard(terminalProxyCommand)
        isProxyCommandCopied = true
        copyConfirmGeneration &+= 1
        let myGeneration = copyConfirmGeneration
        copyConfirmTask?.cancel()
        copyConfirmTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.copyConfirmGeneration == myGeneration {
                    self.copyConfirmTask = nil
                }
            }
            do {
                try await self.clock.sleep(for: Motion.copyConfirmation)
            } catch {
                return
            }
            guard !Task.isCancelled, self.copyConfirmGeneration == myGeneration, self.isPanelOpen else {
                return
            }
            self.isProxyCommandCopied = false
            self.dismissPanel()
        }
    }

    public func requestCheckForUpdates() {
        guard canCheckForUpdates else { return }
        dismissPanel()
        onCheckForUpdates?()
    }

    public func requestOpenMainWindow() {
        dismissPanel()
        onOpenMainWindow?()
    }

    public func requestOpenSettings() {
        dismissPanel()
        onOpenSettings?()
    }

    public func requestQuit() {
        dismissPanel()
        onQuit?()
    }

    public func requestRestartCore() {
        closeFlyout()
        onRestartCore?()
    }

    public func requestOpenLogsFolder() {
        dismissPanel()
        onOpenLogsFolder?()
    }

    /// Fetches HTTP rule/proxy providers and refreshes `geoUpdatedAt` for the `.core` flyout.
    public func refreshCoreMaintenance() async {
        coreLoadGeneration &+= 1
        await refreshCoreMaintenance(generation: coreLoadGeneration)
    }

    /// Closes all active core connections, shows `"Closed"` briefly, then closes the flyout.
    public func closeAllConnections() {
        runConfirmedCoreAction(
            taskSlot: \.closeConnectionsTask,
            generationSlot: \.closeConnectionsGeneration,
            statusSlot: \.closeConnectionsStatus
        ) { client in
            try await client.closeAllConnections()
        }
    }

    /// Re-reads the latest GEO database timestamp from `geoUpdatedAtProvider`.
    public func refreshGeoUpdatedAt() {
        geoUpdatedAt = geoUpdatedAtProvider()
    }

    /// Cancels any in-flight GEO update started from the menu bar flyout.
    public func cancelGeoUpdate() {
        geoUpdateGeneration &+= 1
        geoUpdateTask?.cancel()
        geoUpdateTask = nil
        if geoUpdateStatus == .running {
            geoUpdateStatus = .idle
            syncKeyboardRows()
        }
    }

    /// Updates GEO databases in place while keeping the `.core` flyout open.
    public func updateGeoData() {
        guard isCoreRunning, let client = coreClientProvider(), geoUpdateStatus != .running else { return }
        geoUpdateGeneration &+= 1
        let myGeneration = geoUpdateGeneration
        geoUpdateTask?.cancel()
        geoUpdateStatus = .running
        syncKeyboardRows()
        geoUpdateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.geoUpdateGeneration == myGeneration {
                    self.geoUpdateTask = nil
                }
            }
            do throws(MihomoError) {
                if let onUpdateGeoData = self.onUpdateGeoData {
                    try await onUpdateGeoData()
                } else {
                    try await client.updateGeoData()
                }
            } catch .cancelled {
                if self.geoUpdateGeneration == myGeneration {
                    self.geoUpdateStatus = .idle
                    self.syncKeyboardRows()
                }
                return
            } catch {
                Log.menuBar.error("updating GEO database failed: \(String(describing: error), privacy: .private)")
                guard !Task.isCancelled, self.geoUpdateGeneration == myGeneration, self.activeFlyout == .core else {
                    return
                }
                self.geoUpdateStatus = .failed(tooltip: CoreMaintenanceText.errorReason(error))
                self.syncKeyboardRows()
                return
            }
            guard !Task.isCancelled, self.geoUpdateGeneration == myGeneration, self.activeFlyout == .core else {
                return
            }
            self.geoUpdatedAt = self.nowProvider()
            self.geoUpdateStatus = .idle
            self.syncKeyboardRows()
        }
    }

    /// Concurrently updates all HTTP rule providers while keeping the `.core` flyout open.
    public func updateRuleProviders() {
        let names = httpRuleProviders.map(\.name)
        runProviderUpdates(
            names: names,
            taskSlot: \.ruleProvidersTask,
            generationSlot: \.ruleProvidersGeneration,
            statusSlot: \.ruleProvidersUpdateStatus,
            updatedAtSlot: \.ruleProvidersUpdatedAt
        ) { client, name in
            try await client.updateRuleProvider(named: name)
        }
    }

    /// Concurrently updates all HTTP proxy providers while keeping the `.core` flyout open.
    public func updateProxyProviders() {
        let names = httpProxyProviders.map(\.name)
        runProviderUpdates(
            names: names,
            taskSlot: \.proxyProvidersTask,
            generationSlot: \.proxyProvidersGeneration,
            statusSlot: \.proxyProvidersUpdateStatus,
            updatedAtSlot: \.proxyProvidersUpdatedAt
        ) { client, name in
            try await client.updateProxyProvider(named: name)
        }
    }

    /// Flushes the core's DNS cache, shows `"Cleared"` briefly, then closes the flyout.
    public func clearDNSCache() {
        runConfirmedCoreAction(
            taskSlot: \.dnsCacheTask,
            generationSlot: \.dnsCacheGeneration,
            statusSlot: \.dnsCacheStatus
        ) { client in
            try await client.flushDNSCache()
        }
    }

    /// Flushes the core's Fake-IP pool, shows `"Cleared"` briefly, then closes the flyout.
    public func clearFakeIPCache() {
        guard usesFakeIP else { return }
        runConfirmedCoreAction(
            taskSlot: \.fakeIPCacheTask,
            generationSlot: \.fakeIPCacheGeneration,
            statusSlot: \.fakeIPCacheStatus
        ) { client in
            try await client.flushFakeIPCache()
        }
    }

    // MARK: Row anchors & flyout metrics

    public func setRowAnchor(_ rowID: String, topOffset: CGFloat) {
        rowAnchors[rowID] = topOffset
    }

    public func rowAnchor(for rowID: String) -> CGFloat {
        rowAnchors[rowID] ?? 0
    }

    /// Number of grouped sections shown in `flyout`.
    public func flyoutSectionCount(for flyout: Flyout) -> Int {
        flyout == .core ? 4 : 1
    }

    /// Computes the natural height of `flyout` capped to whole rows within `maxHeight`.
    public func flyoutContentHeight(for flyout: Flyout, cappedAt maxHeight: CGFloat) -> CGFloat {
        switch flyout {
        case .subscriptions:
            return SubscriptionsFlyoutLayout(subscriptionCount: subscriptions.count).height(cappedAt: maxHeight)
        case .groups(selectedGroup: nil):
            return ProxyFlyoutLayout.groups(count: proxyGroups.count).height(cappedAt: maxHeight)
        case .groups(selectedGroup: .some(let groupName)):
            return ProxyFlyoutLayout.nodes(
                count: listedMembers(ofGroup: groupName).count,
                showsSearch: showsSearch(inGroup: groupName)
            ).height(cappedAt: maxHeight)
        case .global:
            return ProxyFlyoutLayout.globalNodes(
                count: listedMembers(ofGroup: Self.globalGroupName).count
            ).height(cappedAt: maxHeight)
        case .core:
            return FlyoutShellLayout(
                flyout: flyout,
                rows: flyoutRows(for: flyout).count,
                sections: flyoutSectionCount(for: flyout)
            ).height(cappedAt: maxHeight)
        case .issues:
            return IssuesFlyoutLayout(issueCount: issues.count).height(cappedAt: maxHeight)
        }
    }

    /// Computes the maximum height the flyout window may need across levels of `flyout.kind`.
    public func flyoutRoomHeight(for flyout: Flyout, cappedAt maxHeight: CGFloat) -> CGFloat {
        switch flyout.kind {
        case .groups:
            let rootHeight = flyoutContentHeight(for: .groups(selectedGroup: nil), cappedAt: maxHeight)
            let maxPushedHeight =
                proxyGroups.map { group in
                    ProxyFlyoutLayout.nodes(
                        count: totalMemberCount(ofGroup: group.name),
                        showsSearch: showsSearch(inGroup: group.name)
                    ).height(cappedAt: maxHeight)
                }.max() ?? 0
            return max(rootHeight, maxPushedHeight)
        case .global:
            return ProxyFlyoutLayout.globalNodes(
                count: totalMemberCount(ofGroup: Self.globalGroupName)
            ).height(cappedAt: maxHeight)
        case .subscriptions, .core, .issues:
            return flyoutContentHeight(for: flyout, cappedAt: maxHeight)
        }
    }

    // MARK: Keyboard routing

    @discardableResult
    public func moveFocusUp() -> Bool {
        syncKeyboardRows()
        return keyboard.moveUp() != .ignored
    }

    @discardableResult
    public func moveFocusDown() -> Bool {
        syncKeyboardRows()
        return keyboard.moveDown() != .ignored
    }

    @discardableResult
    public func openFocusedSubmenu() -> Bool {
        syncKeyboardRows()
        if !keyboard.isFlyoutOpen, keyboard.mainFocusedRowID == PanelRowID.outboundMode {
            return stepOutboundMode(delta: 1)
        }
        guard case .openFlyout(let rowID) = keyboard.openSubmenu() else { return false }
        return openSubmenu(forRowID: rowID, focusFirst: true)
    }

    @discardableResult
    public func goBackFromKeyboard() -> Bool {
        syncKeyboardRows()
        if !keyboard.isFlyoutOpen, keyboard.mainFocusedRowID == PanelRowID.outboundMode {
            return stepOutboundMode(delta: -1)
        }
        switch keyboard.goBack() {
        case .popFlyoutLevel:
            popGroup()
            return true
        case .closeFlyout:
            closeFlyout()
            return true
        default:
            return false
        }
    }

    /// Triggers a focused flyout row's hover-revealed secondary action from the keyboard (`Space`):
    /// single-node delay test in `.groups`/`.global`, or single-subscription refresh in `.subscriptions`.
    @discardableResult
    public func performSecondaryActionOnFocusedRow() -> Bool {
        syncKeyboardRows()
        guard keyboard.isFlyoutOpen, let rowID = keyboard.flyoutFocusedRowID else { return false }
        if rowID.hasPrefix(PanelRowID.nodePrefix) {
            let nodeName = String(rowID.dropFirst(PanelRowID.nodePrefix.count))
            guard isTestableNode(nodeName), !isTesting(nodeName) else { return false }
            testNode(nodeName)
            return true
        }
        if let id = PanelRowID.subscriptionID(fromItemRowID: rowID),
            subscriptions.contains(where: { $0.id == id }),
            !updatingSubscriptionIDs.contains(id)
        {
            updateSubscription(id)
            return true
        }
        return false
    }

    /// Steps the Outbound Mode segmented control forward or backward from the keyboard.
    @discardableResult
    public func stepOutboundMode(delta: Int) -> Bool {
        guard isCoreRunning else { return false }
        let modes = ProxyMode.allCases
        guard let currentIndex = modes.firstIndex(of: outboundMode) else { return false }
        let nextIndex = (currentIndex + delta % modes.count + modes.count) % modes.count
        selectMode(modes[nextIndex])
        return true
    }

    /// Notifies `MenuBarController` to re-measure the issues flyout when the issue count changes.
    func notifyIssuesFlyoutLayoutChanged() {
        guard activeFlyout?.kind == .issues else { return }
        syncKeyboardRows()
        onFlyoutLayoutChange?()
    }

    /// Notifies `MenuBarController` to re-measure the subscriptions flyout when the subscription count changes.
    func notifySubscriptionsFlyoutLayoutChanged() {
        guard activeFlyout?.kind == .subscriptions else { return }
        syncKeyboardRows()
        onFlyoutLayoutChange?()
    }

    @discardableResult
    public func activateFocusedRow() -> Bool {
        syncKeyboardRows()
        guard case .activate(let rowID) = keyboard.activate() else { return false }
        return activateRow(rowID: rowID, viaKeyboard: true)
    }

    @discardableResult
    public func activateRow(rowID: String, viaKeyboard: Bool = false) -> Bool {
        if rowID.hasPrefix(PanelRowID.groupPrefix) {
            let groupName = String(rowID.dropFirst(PanelRowID.groupPrefix.count))
            pushGroup(groupName, focusFirst: viaKeyboard)
            return true
        }
        if rowID.hasPrefix(PanelRowID.nodePrefix) {
            let nodeName = String(rowID.dropFirst(PanelRowID.nodePrefix.count))
            switch activeFlyout {
            case .groups(let groupName?):
                selectMember(nodeName, inGroup: groupName)
                return true
            case .global:
                selectMember(nodeName, inGroup: Self.globalGroupName)
                return true
            default:
                return false
            }
        }

        switch rowID {
        case PanelRowID.issues:
            let active = issues
            guard !active.isEmpty else { return false }
            if opensIssuesFlyout {
                let anchor = max(rowAnchor(for: rowID), 9)
                if viaKeyboard {
                    openFlyout(.issues, anchorOffset: anchor, focusFirst: true)
                } else {
                    toggleFlyout(.issues, anchorOffset: anchor)
                }
                return true
            }
            guard let action = active.first?.action else { return false }
            performIssueAction(action)
            return true
        case PanelRowID.outboundMode:
            return stepOutboundMode(delta: 1)
        case PanelRowID.nodeHeaderUnpin:
            guard case .groups(let groupName?) = activeFlyout, isGroupPinned(groupName) else { return false }
            unpinGroup(groupName)
            return true
        case PanelRowID.nodeHeaderSort:
            guard activeFlyout?.kind == .groups || activeFlyout?.kind == .global else { return false }
            cycleNodeOrder()
            return true
        case PanelRowID.nodeHeaderTestAll:
            switch activeFlyout {
            case .groups(let groupName?):
                guard !isTestingAll, testableMemberCount(ofGroup: groupName) > 0 else { return false }
                testAll(inGroup: groupName)
                return true
            case .global:
                guard !isTestingAll, testableMemberCount(ofGroup: Self.globalGroupName) > 0 else { return false }
                testAll(inGroup: Self.globalGroupName)
                return true
            default:
                return false
            }
        case PanelRowID.subscriptions:
            if subscriptionsLoadError != nil || subscriptions.isEmpty {
                requestOpenMainWindow()
            } else if viaKeyboard {
                openFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.subscriptionEmptyImport:
            guard !isImportingFromClipboard else { return false }
            importSubscriptionFromClipboard()
            return true
        case PanelRowID.groups:
            guard isCoreRunning, outboundMode == .rule else { return false }
            if viaKeyboard {
                openFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.globalNode:
            guard isCoreRunning, outboundMode == .global else { return false }
            if viaKeyboard {
                openFlyout(.global, anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.global, anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.copyProxyCommand:
            copyTerminalProxyCommand()
            return true
        case PanelRowID.core:
            if viaKeyboard {
                openFlyout(.core, anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.core, anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.checkForUpdates:
            guard canCheckForUpdates else { return false }
            requestCheckForUpdates()
            return true
        case PanelRowID.settings:
            requestOpenSettings()
            return true
        case PanelRowID.quit:
            requestQuit()
            return true
        case PanelRowID.subscriptionUpdateAll:
            guard !isUpdatingAllSubscriptions, !subscriptions.isEmpty else { return false }
            updateAllSubscriptions()
            return true
        case PanelRowID.subscriptionImportClipboard:
            guard !isImportingFromClipboard else { return false }
            importSubscriptionFromClipboard()
            return true
        case PanelRowID.subscriptionManage:
            requestOpenMainWindow()
            return true
        case PanelRowID.coreCloseConnections:
            guard isCoreRunning else { return false }
            closeAllConnections()
            return true
        case PanelRowID.coreRestart:
            requestRestartCore()
            return true
        case PanelRowID.coreUpdateGeo:
            guard isCoreRunning else { return false }
            updateGeoData()
            return true
        case PanelRowID.coreUpdateRuleProviders:
            guard isCoreRunning, !httpRuleProviders.isEmpty else { return false }
            updateRuleProviders()
            return true
        case PanelRowID.coreUpdateProxyProviders:
            guard isCoreRunning, !httpProxyProviders.isEmpty else { return false }
            updateProxyProviders()
            return true
        case PanelRowID.coreClearDNSCache:
            guard isCoreRunning else { return false }
            clearDNSCache()
            return true
        case PanelRowID.coreClearFakeIPCache:
            guard isCoreRunning, usesFakeIP else { return false }
            clearFakeIPCache()
            return true
        case PanelRowID.coreOpenLogs:
            requestOpenLogsFolder()
            return true
        default:
            if let id = PanelRowID.subscriptionID(fromItemRowID: rowID),
                subscriptions.contains(where: { $0.id == id })
            {
                selectSubscription(id)
                return true
            }
            if let issueID = PanelRowID.issueID(fromRowID: rowID),
                let issue = issues.first(where: { $0.id == issueID })
            {
                guard let action = issue.action else { return false }
                performIssueAction(action)
                return true
            }
            return false
        }
    }

    // MARK: Row definitions & keyboard sync

    var mainPanelRows: [NavigableRow] {
        currentMainPanelRows()
    }

    func currentMainPanelRows() -> [NavigableRow] {
        var rows: [NavigableRow] = []
        let activeIssues = issues
        if !activeIssues.isEmpty {
            let opensFlyout = opensIssuesFlyout
            if opensFlyout || activeIssues.first?.action != nil {
                rows.append(
                    NavigableRow(id: PanelRowID.issues, isEnabled: true, opensFlyout: opensFlyout)
                )
            }
        }
        rows.append(NavigableRow(id: PanelRowID.outboundMode, isEnabled: isCoreRunning))
        if subscriptionsLoadError != nil {
            rows.append(NavigableRow(id: PanelRowID.subscriptions, opensFlyout: false))
        } else if subscriptions.isEmpty {
            rows.append(NavigableRow(id: PanelRowID.subscriptions, opensFlyout: false))
            if clipboardSubscriptionURL != nil {
                rows.append(
                    NavigableRow(
                        id: PanelRowID.subscriptionEmptyImport,
                        isEnabled: !isImportingFromClipboard
                    )
                )
            }
        } else {
            rows.append(NavigableRow(id: PanelRowID.subscriptions, opensFlyout: true))
        }
        switch outboundMode {
        case .rule:
            rows.append(NavigableRow(id: PanelRowID.groups, isEnabled: isCoreRunning, opensFlyout: true))
        case .global:
            rows.append(NavigableRow(id: PanelRowID.globalNode, isEnabled: isCoreRunning, opensFlyout: true))
        case .direct:
            break
        }
        rows.append(contentsOf: [
            NavigableRow(id: PanelRowID.copyProxyCommand),
            NavigableRow(id: PanelRowID.core, opensFlyout: true),
            NavigableRow(id: PanelRowID.checkForUpdates, isEnabled: canCheckForUpdates),
            NavigableRow(id: PanelRowID.settings),
            NavigableRow(id: PanelRowID.quit),
        ])
        return rows
    }

    func flyoutRows(for flyout: Flyout) -> [NavigableRow] {
        switch flyout {
        case .subscriptions:
            let itemRows = subscriptions.map {
                NavigableRow(id: PanelRowID.subscriptionItem($0.id))
            }
            let actionRows = [
                NavigableRow(
                    id: PanelRowID.subscriptionUpdateAll,
                    isEnabled: !isUpdatingAllSubscriptions && !subscriptions.isEmpty
                ),
                NavigableRow(
                    id: PanelRowID.subscriptionImportClipboard,
                    isEnabled: !isImportingFromClipboard
                ),
                NavigableRow(id: PanelRowID.subscriptionManage),
            ]
            return itemRows + actionRows
        case .groups(selectedGroup: nil):
            return proxyGroups.map { NavigableRow(id: PanelRowID.group($0.name), opensFlyout: true) }
        case .groups(selectedGroup: .some(let groupName)):
            var rows = listedMembers(ofGroup: groupName).map { NavigableRow(id: PanelRowID.node($0)) }
            rows.append(NavigableRow(id: PanelRowID.nodeHeaderUnpin, isEnabled: isGroupPinned(groupName)))
            rows.append(NavigableRow(id: PanelRowID.nodeHeaderSort))
            rows.append(
                NavigableRow(
                    id: PanelRowID.nodeHeaderTestAll,
                    isEnabled: !isTestingAll && testableMemberCount(ofGroup: groupName) > 0
                )
            )
            return rows
        case .global:
            var rows = listedMembers(ofGroup: Self.globalGroupName).map { NavigableRow(id: PanelRowID.node($0)) }
            rows.append(NavigableRow(id: PanelRowID.nodeHeaderSort))
            rows.append(
                NavigableRow(
                    id: PanelRowID.nodeHeaderTestAll,
                    isEnabled: !isTestingAll && testableMemberCount(ofGroup: Self.globalGroupName) > 0
                )
            )
            return rows
        case .core:
            var rows: [NavigableRow] = [
                NavigableRow(
                    id: PanelRowID.coreCloseConnections,
                    isEnabled: isCoreRunning && closeConnectionsStatus != .running
                        && closeConnectionsStatus != .confirmed
                ),
                NavigableRow(id: PanelRowID.coreRestart),
                NavigableRow(
                    id: PanelRowID.coreUpdateGeo,
                    isEnabled: isCoreRunning && geoUpdateStatus != .running
                ),
            ]
            if !httpRuleProviders.isEmpty {
                rows.append(
                    NavigableRow(
                        id: PanelRowID.coreUpdateRuleProviders,
                        isEnabled: isCoreRunning && ruleProvidersUpdateStatus != .updating
                    )
                )
            }
            if !httpProxyProviders.isEmpty {
                rows.append(
                    NavigableRow(
                        id: PanelRowID.coreUpdateProxyProviders,
                        isEnabled: isCoreRunning && proxyProvidersUpdateStatus != .updating
                    )
                )
            }
            rows.append(
                NavigableRow(
                    id: PanelRowID.coreClearDNSCache,
                    isEnabled: isCoreRunning && dnsCacheStatus != .running && dnsCacheStatus != .confirmed
                )
            )
            if usesFakeIP {
                rows.append(
                    NavigableRow(
                        id: PanelRowID.coreClearFakeIPCache,
                        isEnabled: isCoreRunning && fakeIPCacheStatus != .running && fakeIPCacheStatus != .confirmed
                    )
                )
            }
            rows.append(NavigableRow(id: PanelRowID.coreOpenLogs))
            return rows
        case .issues:
            return issues.map { NavigableRow(id: PanelRowID.issue($0.id), isEnabled: $0.action != nil) }
        }
    }

    // MARK: Private helpers

    private func prepareCoreFlyout() {
        resetCoreStatuses()
        geoUpdatedAt = geoUpdatedAtProvider()
        httpRuleProviders = []
        httpProxyProviders = []
        ruleProvidersUpdatedAt = nil
        proxyProvidersUpdatedAt = nil
        syncKeyboardRows()
        observeCoreStateForCoreFlyout()
        guard isCoreRunning else { return }
        scheduleCoreMaintenanceRefresh()
    }

    private func scheduleCoreMaintenanceRefresh() {
        coreLoadGeneration &+= 1
        let myGeneration = coreLoadGeneration
        coreLoadTask?.cancel()
        coreLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshCoreMaintenance(generation: myGeneration)
        }
    }

    /// Re-fetches core maintenance providers if `coreState` transitions while `.core` stays open
    /// (e.g. opened while the core was `.starting` and it finishes starting shortly after).
    private func observeCoreStateForCoreFlyout() {
        guard activeFlyout == .core else { return }
        let wasRunning = isCoreRunning
        withObservationTracking {
            _ = self.coreState
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeFlyout == .core else { return }
                let nowRunning = self.isCoreRunning
                if nowRunning != wasRunning {
                    self.scheduleCoreMaintenanceRefresh()
                }
                self.observeCoreStateForCoreFlyout()
            }
        }
    }

    private func refreshCoreMaintenance(generation myGeneration: UInt64) async {
        defer {
            if coreLoadGeneration == myGeneration {
                coreLoadTask = nil
            }
        }
        geoUpdatedAt = geoUpdatedAtProvider()
        guard isCoreRunning, let client = coreClientProvider() else {
            httpRuleProviders = []
            httpProxyProviders = []
            ruleProvidersUpdatedAt = nil
            proxyProvidersUpdatedAt = nil
            syncKeyboardRows()
            onFlyoutLayoutChange?()
            return
        }

        async let rulesTask = fetchRuleProviders(using: client)
        async let proxiesTask = fetchProxyProviders(using: client)
        let (rules, proxies) = await (rulesTask, proxiesTask)

        guard !Task.isCancelled, coreLoadGeneration == myGeneration, activeFlyout == .core, isCoreRunning else {
            return
        }

        let nextRules = (rules?.providers.values.filter { $0.vehicleType == "HTTP" } ?? [])
            .sorted { $0.name < $1.name }
        let nextProxies = (proxies?.providers.values.filter { $0.vehicleType == "HTTP" } ?? [])
            .sorted { $0.name < $1.name }
        httpRuleProviders = nextRules
        httpProxyProviders = nextProxies
        ruleProvidersUpdatedAt = ProviderTimestamp.oldest(in: nextRules.map(\.updatedAt))
        proxyProvidersUpdatedAt = ProviderTimestamp.oldest(in: nextProxies.map(\.updatedAt))
        syncKeyboardRows()
        onFlyoutLayoutChange?()
    }

    private func fetchRuleProviders(using client: any MihomoClient) async -> RuleProviderList? {
        do throws(MihomoError) {
            return try await client.ruleProviders()
        } catch .cancelled {
            return nil
        } catch {
            Log.menuBar.error("loading rule providers failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private func fetchProxyProviders(using client: any MihomoClient) async -> ProxyProviderList? {
        do throws(MihomoError) {
            return try await client.proxyProviders()
        } catch .cancelled {
            return nil
        } catch {
            Log.menuBar.error("loading proxy providers failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private func runConfirmedCoreAction(
        taskSlot: ReferenceWritableKeyPath<MenuBarModel, Task<Void, Never>?>,
        generationSlot: ReferenceWritableKeyPath<MenuBarModel, UInt64>,
        statusSlot: ReferenceWritableKeyPath<MenuBarModel, CoreActionStatus>,
        operation: @escaping @MainActor (any MihomoClient) async throws -> Void
    ) {
        let current = self[keyPath: statusSlot]
        guard isCoreRunning, let client = coreClientProvider(), current != .running, current != .confirmed else {
            return
        }
        self[keyPath: generationSlot] &+= 1
        let myGeneration = self[keyPath: generationSlot]
        self[keyPath: taskSlot]?.cancel()
        self[keyPath: statusSlot] = .running
        syncKeyboardRows()
        self[keyPath: taskSlot] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self[keyPath: generationSlot] == myGeneration {
                    self[keyPath: taskSlot] = nil
                }
            }
            do {
                try await operation(client)
            } catch MihomoError.cancelled {
                if self[keyPath: generationSlot] == myGeneration {
                    self[keyPath: statusSlot] = .idle
                    self.syncKeyboardRows()
                }
                return
            } catch {
                let mihomoError = (error as? MihomoError) ?? .unreachable(error.localizedDescription)
                Log.menuBar.error("core action failed: \(String(describing: mihomoError), privacy: .private)")
                guard !Task.isCancelled, self[keyPath: generationSlot] == myGeneration, self.activeFlyout == .core
                else {
                    return
                }
                self[keyPath: statusSlot] = .failed(tooltip: CoreMaintenanceText.errorReason(mihomoError))
                self.syncKeyboardRows()
                return
            }

            guard !Task.isCancelled, self[keyPath: generationSlot] == myGeneration, self.activeFlyout == .core else {
                return
            }
            self[keyPath: statusSlot] = .confirmed
            do {
                try await self.clock.sleep(for: Motion.copyConfirmation)
            } catch {
                return
            }
            guard !Task.isCancelled, self[keyPath: generationSlot] == myGeneration, self.activeFlyout == .core else {
                return
            }
            self[keyPath: statusSlot] = .idle
            self.closeFlyout()
        }
    }

    private func runProviderUpdates(
        names: [String],
        taskSlot: ReferenceWritableKeyPath<MenuBarModel, Task<Void, Never>?>,
        generationSlot: ReferenceWritableKeyPath<MenuBarModel, UInt64>,
        statusSlot: ReferenceWritableKeyPath<MenuBarModel, CoreProviderUpdateStatus>,
        updatedAtSlot: ReferenceWritableKeyPath<MenuBarModel, Date?>,
        update: @escaping @Sendable (any MihomoClient, String) async throws -> Void
    ) {
        guard isCoreRunning, let client = coreClientProvider(), !names.isEmpty,
            self[keyPath: statusSlot] != .updating
        else {
            return
        }
        self[keyPath: generationSlot] &+= 1
        let myGeneration = self[keyPath: generationSlot]
        self[keyPath: taskSlot]?.cancel()
        self[keyPath: statusSlot] = .updating
        syncKeyboardRows()
        self[keyPath: taskSlot] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self[keyPath: generationSlot] == myGeneration {
                    self[keyPath: taskSlot] = nil
                }
            }
            let failures: [(name: String, error: MihomoError)] = await withTaskGroup(
                of: (String, MihomoError?).self
            ) { group in
                for name in names {
                    group.addTask {
                        do {
                            try await update(client, name)
                            return (name, nil)
                        } catch {
                            let mihomoError = (error as? MihomoError) ?? .unreachable(error.localizedDescription)
                            return (name, mihomoError)
                        }
                    }
                }
                var collected: [(name: String, error: MihomoError)] = []
                for await (name, error) in group {
                    if let error {
                        collected.append((name: name, error: error))
                    }
                }
                return collected.sorted { $0.name < $1.name }
            }

            guard !Task.isCancelled, self[keyPath: generationSlot] == myGeneration, self.activeFlyout == .core else {
                return
            }
            if failures.isEmpty {
                self[keyPath: updatedAtSlot] = self.nowProvider()
                self[keyPath: statusSlot] = .idle
            } else {
                let failedCount = failures.count
                let succeededCount = names.count - failedCount
                let tooltip = CoreMaintenanceText.providerFailuresTooltip(failures)
                Log.menuBar.error("provider updates had \(failedCount) failure(s)")
                self[keyPath: statusSlot] = .failed(succeeded: succeededCount, failed: failedCount, tooltip: tooltip)
            }
            self.syncKeyboardRows()
        }
    }

    private func cancelCopyConfirmation() {
        copyConfirmGeneration &+= 1
        copyConfirmTask?.cancel()
        copyConfirmTask = nil
        isProxyCommandCopied = false
    }

    private func cancelCoreFlyoutWork() {
        coreLoadGeneration &+= 1
        coreLoadTask?.cancel()
        coreLoadTask = nil
        closeConnectionsGeneration &+= 1
        closeConnectionsTask?.cancel()
        closeConnectionsTask = nil
        geoUpdateGeneration &+= 1
        geoUpdateTask?.cancel()
        geoUpdateTask = nil
        ruleProvidersGeneration &+= 1
        ruleProvidersTask?.cancel()
        ruleProvidersTask = nil
        proxyProvidersGeneration &+= 1
        proxyProvidersTask?.cancel()
        proxyProvidersTask = nil
        dnsCacheGeneration &+= 1
        dnsCacheTask?.cancel()
        dnsCacheTask = nil
        fakeIPCacheGeneration &+= 1
        fakeIPCacheTask?.cancel()
        fakeIPCacheTask = nil
        resetCoreStatuses()
    }

    private func resetCoreStatuses() {
        closeConnectionsStatus = .idle
        geoUpdateStatus = .idle
        ruleProvidersUpdateStatus = .idle
        proxyProvidersUpdateStatus = .idle
        dnsCacheStatus = .idle
        fakeIPCacheStatus = .idle
    }

    private func openSubmenu(forRowID rowID: String, focusFirst: Bool) -> Bool {
        if rowID.hasPrefix(PanelRowID.groupPrefix) {
            let groupName = String(rowID.dropFirst(PanelRowID.groupPrefix.count))
            pushGroup(groupName, focusFirst: focusFirst)
            return true
        }
        switch rowID {
        case PanelRowID.issues:
            guard opensIssuesFlyout else { return false }
            openFlyout(.issues, anchorOffset: max(rowAnchor(for: rowID), 9), focusFirst: focusFirst)
            return true
        case PanelRowID.subscriptions:
            guard subscriptionsLoadError == nil, !subscriptions.isEmpty else { return false }
            openFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.groups:
            guard isCoreRunning, outboundMode == .rule else { return false }
            openFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.globalNode:
            guard isCoreRunning, outboundMode == .global else { return false }
            openFlyout(.global, anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.core:
            openFlyout(.core, anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        default:
            return false
        }
    }

    private func syncKeyboardRowsIfOpen() {
        guard isPanelOpen else { return }
        syncKeyboardRows()
    }

    private func isFlyoutKindCompatible(_ kind: FlyoutKind, with mode: ProxyMode) -> Bool {
        switch kind {
        case .subscriptions, .core, .issues: true
        case .groups: mode == .rule
        case .global: mode == .global
        }
    }

    private func syncKeyboardRows() {
        keyboard.setMainRows(currentMainPanelRows())
        if let activeFlyout {
            keyboard.setFlyoutState(
                isOpen: true,
                isPushed: activeFlyout.isPushedLevel,
                rows: flyoutRows(for: activeFlyout)
            )
        }
    }

    private func syncKeyboardFlyoutState(focusFirst: Bool) {
        if let activeFlyout {
            keyboard.setFlyoutState(
                isOpen: true,
                isPushed: activeFlyout.isPushedLevel,
                rows: flyoutRows(for: activeFlyout),
                focusFirst: focusFirst
            )
        } else {
            keyboard.setFlyoutState(isOpen: false)
        }
    }

    // MARK: Private delay test & session helpers

    private func observeModeAndCoreState() {
        let previousMode = outboundMode
        let previousRunning = isCoreRunning
        withObservationTracking {
            _ = outboundMode
            _ = isCoreRunning
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.outboundMode != previousMode || self.isCoreRunning != previousRunning {
                    self.reconcileModeAndCoreState()
                }
                self.observeModeAndCoreState()
            }
        }
    }

    private func reconcileModeAndCoreState() {
        let mode = outboundMode
        let running = isCoreRunning
        if let kind = activeFlyout?.kind {
            let proxyFlyoutUnavailable = !running && (kind == .groups || kind == .global)
            if proxyFlyoutUnavailable || !isFlyoutKindCompatible(kind, with: mode) {
                activeFlyout = nil
            }
        }
        keyboard.setMainRows(currentMainPanelRows())
    }

    private func observeHeroStreamDemands() {
        withObservationTracking {
            syncHeroStreamDemands()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeHeroStreamDemands()
            }
        }
    }

    private func syncHeroStreamDemands() {
        guard let session else { return }
        if isPanelOpen, isCoreRunning {
            session.setDemands([.traffic, .connections], for: Self.heroStreamConsumerID)
        } else {
            session.clearDemands(for: Self.heroStreamConsumerID)
        }
    }

    private func observeSessionState() {
        withObservationTracking {
            let attached = session?.isAttached ?? false
            let hasProxies = session?.proxies != nil
            if !attached || !hasProxies {
                if !testingNodes.isEmpty || isTestingAll {
                    cancelRunningDelayTests()
                }
                if !testedLatencies.isEmpty {
                    testedLatencies.removeAll()
                }
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeSessionState()
            }
        }
    }

    private func captureBaselineLatenciesIfNeeded() {
        guard latenciesBeforeTests == nil else { return }
        var snapshot: [String: ProxyLatency] = [:]
        for (name, node) in nodesByName where !node.isGroup {
            if let value = leafLatency(of: name, in: nodesByName) {
                snapshot[name] = value
            }
        }
        latenciesBeforeTests = snapshot
    }

    private func cancelTestAll() {
        testAllGeneration &+= 1
        testAllTask?.cancel()
        testAllTask = nil
        isTestingAll = false
    }

    private func performSingleDelayTest(
        node: String, session: CoreSession, url: String, timeout: Duration
    ) async {
        let baselineHistory = nodesByName[node]?.history ?? []
        let outcome = await Self.measureDelay(node: node, session: session, url: url, timeout: timeout)
        applyDelayResult(outcome, for: node, baselineHistory: baselineHistory, session: session)
    }

    private static func measureDelay(
        node: String, session: CoreSession, url: String, timeout: Duration
    ) async -> ProxyLatency? {
        do throws(MihomoError) {
            let result = try await session.testDelay(of: node, url: url, timeout: timeout)
            return result.delay > 0 ? .milliseconds(result.delay) : .timeout
        } catch .cancelled {
            return nil
        } catch .timedOut, .rejected(status: 503, _), .rejected(status: 504, _) {
            return .timeout
        } catch {
            Log.menuBar.error(
                "delay test failed for \(node, privacy: .private): \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    private func applyDelayResult(
        _ outcome: ProxyLatency?,
        for node: String,
        baselineHistory: [DelayPoint],
        session: CoreSession
    ) {
        guard let outcome, !Task.isCancelled, session.isAttached else { return }
        testedLatencies[node] = RecordedLatency(latency: outcome, baselineHistory: baselineHistory)
    }
}

/// Pure height calculation for `ProxyGroupsFlyoutView` and `ProxyNodeListView`.
struct ProxyFlyoutLayout {
    static let topPadding: CGFloat = PanelMetrics.flyoutFirstRowTop
    static let bottomPadding: CGFloat = Metrics.sectionSpacing
    static let headerHeight: CGFloat = Metrics.rowHeight
    static let headerSearchSpacing: CGFloat = 2
    static let dividerSpacing: CGFloat = 4
    static let dividerHeight: CGFloat = 1

    let head: CGFloat
    let rowCount: Int

    var contentTop: CGFloat {
        head > 0 ? Self.dividerSpacing : Self.topPadding
    }

    var fullHeight: CGFloat {
        head + contentTop + CGFloat(max(rowCount, 1)) * Metrics.rowHeight + Self.bottomPadding
    }

    func height(cappedAt maxHeight: CGFloat) -> CGFloat {
        let full = fullHeight
        guard full > maxHeight else { return full }
        let room = maxHeight - head - contentTop - Self.bottomPadding
        let rows = max(1, Int((room / Metrics.rowHeight).rounded(.down)))
        return head + contentTop + CGFloat(rows) * Metrics.rowHeight + Self.bottomPadding
    }

    static func groups(count: Int) -> Self {
        Self(head: 0, rowCount: count)
    }

    static func nodes(count: Int, showsSearch: Bool) -> Self {
        let searchPart = showsSearch ? (headerSearchSpacing + Metrics.searchFieldHeight) : 0
        let head = topPadding + headerHeight + searchPart + dividerSpacing + dividerHeight
        return Self(head: head, rowCount: count)
    }

    static func globalNodes(count: Int) -> Self {
        let head = topPadding + headerHeight + dividerSpacing + dividerHeight
        return Self(head: head, rowCount: count)
    }
}

/// Pure height calculation for `IssuesFlyoutView`.
struct IssuesFlyoutLayout {
    static let topPadding: CGFloat = PanelMetrics.flyoutFirstRowTop
    static let bottomPadding: CGFloat = Metrics.sectionSpacing

    let issueCount: Int

    var fullHeight: CGFloat {
        Self.topPadding + CGFloat(max(issueCount, 1)) * Metrics.twoLineRowHeight + Self.bottomPadding
    }

    func height(cappedAt maxHeight: CGFloat) -> CGFloat {
        let full = fullHeight
        guard full > maxHeight else { return full }
        let room = maxHeight - Self.topPadding - Self.bottomPadding
        let visibleRows = max(1, Int((room / Metrics.twoLineRowHeight).rounded(.down)))
        return Self.topPadding + CGFloat(visibleRows) * Metrics.twoLineRowHeight + Self.bottomPadding
    }
}

/// Pure height calculation for `FlyoutShellView` shell flyouts (`.core`).
struct FlyoutShellLayout {
    static let topPadding: CGFloat = PanelMetrics.flyoutFirstRowTop
    static let bottomPadding: CGFloat = Metrics.sectionSpacing
    static let dividerHeight: CGFloat = 1
    static let sectionDividerSpacing: CGFloat = 4
    static let sectionDividerHeight: CGFloat = dividerHeight + 2 * sectionDividerSpacing

    let rowCount: Int
    let dividers: CGFloat

    init(flyout: Flyout = .core, rows: Int, sections: Int = 1) {
        self.rowCount = rows
        self.dividers = CGFloat(max(sections - 1, 0)) * Self.sectionDividerHeight
    }

    var contentTop: CGFloat {
        Self.topPadding
    }

    var fullHeight: CGFloat {
        contentTop + CGFloat(max(rowCount, 1)) * Metrics.rowHeight + dividers + Self.bottomPadding
    }

    func height(cappedAt maxHeight: CGFloat) -> CGFloat {
        let full = fullHeight
        guard full > maxHeight else { return full }
        let room = maxHeight - contentTop - dividers - Self.bottomPadding
        let rows = max(1, Int((room / Metrics.rowHeight).rounded(.down)))
        return contentTop + CGFloat(rows) * Metrics.rowHeight + dividers + Self.bottomPadding
    }
}
