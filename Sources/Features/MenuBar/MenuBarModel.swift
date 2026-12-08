import DesignSystem
import Foundation
import Observation
import Profiles
import Runtime

/// Which flyout window is shown beside the main panel. Pushing a group's nodes stays
/// inside the `.groups` flyout window.
public enum FlyoutKind: Equatable, Hashable, Sendable {
    case subscriptions
    case groups
    case core
}

/// The active second-level flyout route shown beside the main panel.
public enum Flyout: Equatable, Hashable, Sendable {
    case subscriptions
    case groups(selectedGroup: String?)
    case core

    /// The flyout window kind that hosts this route.
    public var kind: FlyoutKind {
        switch self {
        case .subscriptions: .subscriptions
        case .groups: .groups
        case .core: .core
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

/// Stable identifiers for keyboard-navigable rows in the main panel and shell flyouts.
public enum PanelRowID {
    public static let subscriptions = "main.subscriptions"
    public static let groups = "main.groups"
    public static let core = "main.core"
    public static let settings = "main.settings"
    public static let quit = "main.quit"

    public static let subscriptionActive = "flyout.subscriptions.active"
    public static let subscriptionManage = "flyout.subscriptions.manage"

    public static let groupDefault = "flyout.groups.default"
    public static let groupFallback = "flyout.groups.fallback"

    public static let nodeDirect = "flyout.groups.node.direct"
    public static let nodeReject = "flyout.groups.node.reject"

    public static let coreCloseConnections = "flyout.core.closeConnections"
    public static let coreRestart = "flyout.core.restart"
    public static let coreSettings = "flyout.core.settings"
}

/// Coordinates the menu bar panel's open state, active flyout, keyboard navigation, and
/// action callbacks backed by real `CoreState`.
@Observable
public final class MenuBarModel {
    public private(set) var isPanelOpen = false
    public private(set) var activeFlyout: Flyout? {
        didSet {
            guard activeFlyout != oldValue else { return }
            syncKeyboardFlyoutState(focusFirst: pendingKeyboardFocusFirst)
            pendingKeyboardFocusFirst = false
            onFlyoutChange?()
        }
    }

    /// Distance from the main panel's top edge to the row that opened `activeFlyout`.
    @ObservationIgnored public private(set) var flyoutAnchorOffset: CGFloat = 0

    /// Keyboard navigation state machine for the panel and active flyout.
    public let keyboard = PanelKeyboardNavigator()

    /// Optimistic outbound mode shown while an in-flight mode switch is pending.
    public private(set) var pendingOutboundMode: ProxyMode?

    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let preferredModeProvider: @MainActor () -> ProxyMode
    @ObservationIgnored public var onSelectMode: (@MainActor (ProxyMode) async -> Void)?
    @ObservationIgnored public var onOpenMainWindow: (@MainActor () -> Void)?
    @ObservationIgnored public var onOpenSettings: (@MainActor () -> Void)?
    @ObservationIgnored public var onQuit: (@MainActor () -> Void)?
    @ObservationIgnored public var onPanelOpenChange: (@MainActor (Bool) -> Void)?

    /// Controller hooks so `MenuBarController` stays synchronized without overwriting
    /// caller-provided callbacks like `onPanelOpenChange`.
    @ObservationIgnored package var onFlyoutChange: (@MainActor () -> Void)?
    @ObservationIgnored package var onDismissRequested: (@MainActor () -> Void)?

    @ObservationIgnored private var flyoutClosedByClick: Flyout?
    @ObservationIgnored private var rowAnchors: [String: CGFloat] = [:]
    @ObservationIgnored private var pendingKeyboardFocusFirst = false
    @ObservationIgnored private var modeRequestTask: Task<Void, Never>?
    @ObservationIgnored private var modeRequestGeneration: UInt64 = 0

    public var systemProxyUnavailableReason: String {
        String(
            localized: "System Proxy requires the privileged helper (coming soon).",
            bundle: .module
        )
    }

    public var tunUnavailableReason: String {
        String(
            localized: "TUN Mode requires the privileged helper (coming soon).",
            bundle: .module
        )
    }

    public init(
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        outboundMode: @escaping @MainActor () -> ProxyMode = { .rule },
        onSelectMode: (@MainActor (ProxyMode) async -> Void)? = nil,
        onOpenMainWindow: (@MainActor () -> Void)? = nil,
        onOpenSettings: (@MainActor () -> Void)? = nil,
        onQuit: (@MainActor () -> Void)? = nil,
        onPanelOpenChange: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.coreStateProvider = coreState
        self.preferredModeProvider = outboundMode
        self.onSelectMode = onSelectMode
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.onPanelOpenChange = onPanelOpenChange
        keyboard.setMainRows(Self.mainPanelRows)
    }

    /// Live state of the managed mihomo core.
    public var coreState: CoreState {
        coreStateProvider()
    }

    /// Whether the core is currently running.
    public var isCoreRunning: Bool {
        if case .running = coreState { return true }
        return false
    }

    /// Active outbound routing mode: optimistic selection or live `CoreRunningInfo.mode`
    /// while running, otherwise the caller-provided preferred mode.
    public var outboundMode: ProxyMode {
        if case .running(let info) = coreState {
            return pendingOutboundMode ?? info.mode
        }
        return preferredModeProvider()
    }

    /// Optimistically selects `mode` and forwards the request to `onSelectMode`, snapping
    /// back to the live core mode if the request fails or leaves the core unchanged.
    public func selectMode(_ mode: ProxyMode) {
        guard isCoreRunning, mode != outboundMode else { return }
        pendingOutboundMode = mode
        modeRequestGeneration &+= 1
        let myGeneration = modeRequestGeneration
        modeRequestTask?.cancel()
        modeRequestTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.modeRequestGeneration == myGeneration {
                    self.pendingOutboundMode = nil
                    self.modeRequestTask = nil
                }
            }
            await self?.onSelectMode?(mode)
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

    // MARK: Panel lifecycle

    /// Called when the panel opens.
    public func panelDidOpen() {
        flyoutClosedByClick = nil
        keyboard.setMainRows(Self.mainPanelRows)
        if !isPanelOpen {
            isPanelOpen = true
            onPanelOpenChange?(true)
        }
    }

    /// Called when the panel closes.
    public func panelDidClose() {
        flyoutClosedByClick = nil
        if activeFlyout != nil {
            activeFlyout = nil
        }
        keyboard.reset()
        if isPanelOpen {
            isPanelOpen = false
            onPanelOpenChange?(false)
        }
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
        flyoutAnchorOffset = anchorOffset
        activeFlyout = activeFlyout?.kind == flyout.kind ? nil : flyout
    }

    /// Opens `flyout` at `anchorOffset` below the panel top.
    public func openFlyout(_ flyout: Flyout, anchorOffset: CGFloat, focusFirst: Bool = false) {
        guard isPanelOpen else { return }
        defer { pendingKeyboardFocusFirst = false }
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

    /// Handles `Esc`: pops a pushed flyout level -> closes the flyout -> closes the panel.
    /// Returns `true` if a flyout level or flyout was dismissed and the panel stays open,
    /// or `false` if the panel itself was closed.
    @discardableResult
    public func escape() -> Bool {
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

    // MARK: Actions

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

    // MARK: Row anchors & flyout metrics

    public func setRowAnchor(_ rowID: String, topOffset: CGFloat) {
        rowAnchors[rowID] = topOffset
    }

    public func rowAnchor(for rowID: String) -> CGFloat {
        rowAnchors[rowID] ?? 0
    }

    /// Computes the natural height of `flyout` capped to whole rows within `maxHeight`.
    public func flyoutContentHeight(for flyout: Flyout, cappedAt maxHeight: CGFloat) -> CGFloat {
        FlyoutShellLayout(flyout: flyout, rows: flyoutRows(for: flyout).count).height(cappedAt: maxHeight)
    }

    /// Computes the maximum height the flyout window may need across levels of `flyout.kind`.
    public func flyoutRoomHeight(for flyout: Flyout, cappedAt maxHeight: CGFloat) -> CGFloat {
        switch flyout.kind {
        case .groups:
            let rootHeight = flyoutContentHeight(for: .groups(selectedGroup: nil), cappedAt: maxHeight)
            let pushedHeight = flyoutContentHeight(
                for: .groups(selectedGroup: PanelRowID.groupDefault), cappedAt: maxHeight)
            return max(rootHeight, pushedHeight)
        case .subscriptions, .core:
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
        guard case .openFlyout(let rowID) = keyboard.openSubmenu() else { return false }
        return openSubmenu(forRowID: rowID, focusFirst: true)
    }

    @discardableResult
    public func goBackFromKeyboard() -> Bool {
        syncKeyboardRows()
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

    @discardableResult
    public func activateFocusedRow() -> Bool {
        syncKeyboardRows()
        guard case .activate(let rowID) = keyboard.activate() else { return false }
        return activateRow(rowID: rowID, viaKeyboard: true)
    }

    @discardableResult
    public func activateRow(rowID: String, viaKeyboard: Bool = false) -> Bool {
        switch rowID {
        case PanelRowID.subscriptions:
            if viaKeyboard {
                openFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.groups:
            if viaKeyboard {
                openFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.core:
            if viaKeyboard {
                openFlyout(.core, anchorOffset: rowAnchor(for: rowID), focusFirst: true)
            } else {
                toggleFlyout(.core, anchorOffset: rowAnchor(for: rowID))
            }
            return true
        case PanelRowID.settings:
            requestOpenSettings()
            return true
        case PanelRowID.quit:
            requestQuit()
            return true
        case PanelRowID.subscriptionManage:
            requestOpenMainWindow()
            return true
        case PanelRowID.groupDefault, PanelRowID.groupFallback:
            pushGroup(rowID, focusFirst: viaKeyboard)
            return true
        case PanelRowID.nodeDirect, PanelRowID.nodeReject:
            closeFlyout()
            return true
        case PanelRowID.coreCloseConnections:
            guard isCoreRunning else { return false }
            closeFlyout()
            return true
        case PanelRowID.coreRestart:
            closeFlyout()
            return true
        case PanelRowID.coreSettings:
            requestOpenSettings()
            return true
        default:
            return false
        }
    }

    // MARK: Shell row definitions

    static let mainPanelRows: [NavigableRow] = [
        NavigableRow(id: PanelRowID.subscriptions, opensFlyout: true),
        NavigableRow(id: PanelRowID.groups, opensFlyout: true),
        NavigableRow(id: PanelRowID.core, opensFlyout: true),
        NavigableRow(id: PanelRowID.settings),
        NavigableRow(id: PanelRowID.quit),
    ]

    func flyoutRows(for flyout: Flyout) -> [NavigableRow] {
        switch flyout {
        case .subscriptions:
            [
                NavigableRow(id: PanelRowID.subscriptionActive, isEnabled: false),
                NavigableRow(id: PanelRowID.subscriptionManage),
            ]
        case .groups(selectedGroup: nil):
            [
                NavigableRow(id: PanelRowID.groupDefault, opensFlyout: true),
                NavigableRow(id: PanelRowID.groupFallback, opensFlyout: true),
            ]
        case .groups(selectedGroup: .some):
            [
                NavigableRow(id: PanelRowID.nodeDirect),
                NavigableRow(id: PanelRowID.nodeReject),
            ]
        case .core:
            [
                NavigableRow(id: PanelRowID.coreCloseConnections, isEnabled: isCoreRunning),
                NavigableRow(id: PanelRowID.coreRestart),
                NavigableRow(id: PanelRowID.coreSettings),
            ]
        }
    }

    private func openSubmenu(forRowID rowID: String, focusFirst: Bool) -> Bool {
        switch rowID {
        case PanelRowID.subscriptions:
            openFlyout(.subscriptions, anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.groups:
            openFlyout(.groups(selectedGroup: nil), anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.core:
            openFlyout(.core, anchorOffset: rowAnchor(for: rowID), focusFirst: focusFirst)
            return true
        case PanelRowID.groupDefault, PanelRowID.groupFallback:
            pushGroup(rowID, focusFirst: focusFirst)
            return true
        default:
            return false
        }
    }

    private func syncKeyboardRows() {
        keyboard.setMainRows(Self.mainPanelRows)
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
}

/// Pure height calculation for `FlyoutShellView` so `FlyoutPlacement` matches the view.
struct FlyoutShellLayout {
    static let topPadding: CGFloat = PanelMetrics.flyoutFirstRowTop
    static let bottomPadding: CGFloat = Metrics.sectionSpacing
    static let headerHeight: CGFloat = Metrics.rowHeight
    static let headerBottomSpacing: CGFloat = 4
    static let dividerHeight: CGFloat = 1
    static let contentTopAfterDivider: CGFloat = 4

    let head: CGFloat
    let rowCount: Int

    init(flyout: Flyout, rows: Int) {
        self.rowCount = rows
        if flyout.isPushedLevel {
            self.head = Self.topPadding + Self.headerHeight + Self.headerBottomSpacing + Self.dividerHeight
        } else {
            self.head = 0
        }
    }

    var contentTop: CGFloat {
        head > 0 ? Self.contentTopAfterDivider : Self.topPadding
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
}
