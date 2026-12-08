import AppKit
import Observation

/// Shortcuts handled while the panel or any flyout is open, matching a macOS menu's key equivalents.
public enum PanelShortcut: CaseIterable, Equatable, Sendable {
    /// ⌘, opens Settings.
    case settings
    /// ⌘Q quits Mew.
    case quit

    /// The key pressed with ⌘.
    public var key: String {
        switch self {
        case .settings: ","
        case .quit: "q"
        }
    }

    /// Display string shown at the trailing edge of the row.
    public var label: String { "⌘" + key.uppercased() }

    /// Parses a key-down event: ⌘ alone (ignoring Caps Lock) with a matching key.
    public init?(charactersIgnoringModifiers characters: String?, modifierFlags: NSEvent.ModifierFlags) {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .command, let characters else { return nil }
        guard let shortcut = Self.allCases.first(where: { $0.key == characters.lowercased() }) else {
            return nil
        }
        self = shortcut
    }
}

/// A navigable row registered with `PanelKeyboardNavigator`.
public struct NavigableRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let isEnabled: Bool
    public let opensFlyout: Bool

    public init(id: String, isEnabled: Bool = true, opensFlyout: Bool = false) {
        self.id = id
        self.isEnabled = isEnabled
        self.opensFlyout = opensFlyout
    }
}

/// Result of handling a keyboard navigation command.
public enum KeyboardOutcome: Equatable, Sendable {
    case ignored
    case movedFocus(rowID: String)
    case activate(rowID: String)
    case openFlyout(rowID: String)
    case popFlyoutLevel
    case closeFlyout
    case closePanel
}

/// Pure, unit-testable keyboard navigation state machine for the panel and active flyout.
///
/// Tracks the focused row ID separately for the main panel and the active flyout, skips
/// disabled rows, wraps predictably on `↑`/`↓`, and supports `Return`, `→`, `←`, and `Esc`.
@Observable
public final class PanelKeyboardNavigator {
    public private(set) var mainRows: [NavigableRow] = []
    public private(set) var flyoutRows: [NavigableRow] = []
    public private(set) var mainFocusedRowID: String?
    public private(set) var flyoutFocusedRowID: String?
    public private(set) var isFlyoutOpen = false
    public private(set) var hasPushedFlyoutLevel = false

    @ObservationIgnored private var pushedFromFlyoutRowID: String?
    @ObservationIgnored private var suspendedFlyoutFocusRowID: String?

    public init(mainRows: [NavigableRow] = []) {
        self.mainRows = mainRows
    }

    /// Focused row ID on the currently active surface (flyout when open, otherwise main panel).
    public var focusedRowID: String? {
        isFlyoutOpen ? flyoutFocusedRowID : mainFocusedRowID
    }

    /// Updates the main panel's navigable rows, clearing focus if the focused row vanished or became disabled.
    public func setMainRows(_ rows: [NavigableRow]) {
        mainRows = rows
        if let focused = mainFocusedRowID, !enabledIDs(in: rows).contains(focused) {
            mainFocusedRowID = nil
        }
    }

    /// Updates the flyout's state and navigable rows.
    public func setFlyoutState(
        isOpen: Bool,
        isPushed: Bool = false,
        rows: [NavigableRow] = [],
        focusFirst: Bool = false
    ) {
        let wasOpen = isFlyoutOpen
        let wasPushed = hasPushedFlyoutLevel
        isFlyoutOpen = isOpen
        hasPushedFlyoutLevel = isOpen && isPushed
        flyoutRows = isOpen ? rows : []

        guard isOpen else {
            flyoutFocusedRowID = nil
            pushedFromFlyoutRowID = nil
            suspendedFlyoutFocusRowID = nil
            return
        }

        if !wasOpen {
            flyoutFocusedRowID = focusFirst ? enabledIDs(in: rows).first : nil
            pushedFromFlyoutRowID = nil
            suspendedFlyoutFocusRowID = nil
            return
        }

        if !wasPushed, isPushed {
            pushedFromFlyoutRowID = flyoutFocusedRowID
            flyoutFocusedRowID = focusFirst ? enabledIDs(in: rows).first : nil
            suspendedFlyoutFocusRowID = nil
            return
        }

        if wasPushed, !isPushed {
            let candidate = pushedFromFlyoutRowID
            pushedFromFlyoutRowID = nil
            suspendedFlyoutFocusRowID = nil
            if let candidate, enabledIDs(in: rows).contains(candidate) {
                flyoutFocusedRowID = candidate
            } else {
                flyoutFocusedRowID = focusFirst ? enabledIDs(in: rows).first : nil
            }
            return
        }

        let enabled = enabledIDs(in: rows)
        if let focused = flyoutFocusedRowID {
            if !enabled.contains(focused) {
                if rows.contains(where: { $0.id == focused && !$0.isEnabled }) {
                    suspendedFlyoutFocusRowID = focused
                }
                flyoutFocusedRowID = nil
            } else {
                suspendedFlyoutFocusRowID = nil
            }
        } else if let suspended = suspendedFlyoutFocusRowID {
            if enabled.contains(suspended) {
                flyoutFocusedRowID = suspended
                suspendedFlyoutFocusRowID = nil
            } else if !rows.contains(where: { $0.id == suspended }) {
                suspendedFlyoutFocusRowID = nil
            }
        }
    }

    /// Clears all focus state (when the panel closes).
    public func reset() {
        mainFocusedRowID = nil
        flyoutFocusedRowID = nil
        isFlyoutOpen = false
        hasPushedFlyoutLevel = false
        flyoutRows = []
        pushedFromFlyoutRowID = nil
        suspendedFlyoutFocusRowID = nil
    }

    /// `↑`: moves to the previous enabled row on the active surface, wrapping to the last.
    @discardableResult
    public func moveUp() -> KeyboardOutcome {
        move(direction: -1)
    }

    /// `↓`: moves to the next enabled row on the active surface, wrapping to the first.
    @discardableResult
    public func moveDown() -> KeyboardOutcome {
        move(direction: 1)
    }

    /// `Return`: activates the focused enabled row on the active surface.
    @discardableResult
    public func activate() -> KeyboardOutcome {
        guard let row = focusedEnabledRow else { return .ignored }
        return .activate(rowID: row.id)
    }

    /// `→`: opens a flyout (or pushes into a group) if the focused row has one.
    @discardableResult
    public func openSubmenu() -> KeyboardOutcome {
        guard let row = focusedEnabledRow, row.opensFlyout else { return .ignored }
        return .openFlyout(rowID: row.id)
    }

    /// `←`: pops a pushed flyout level, or closes the flyout and returns focus to the main panel.
    @discardableResult
    public func goBack() -> KeyboardOutcome {
        guard isFlyoutOpen else { return .ignored }
        if hasPushedFlyoutLevel {
            return .popFlyoutLevel
        }
        isFlyoutOpen = false
        hasPushedFlyoutLevel = false
        flyoutFocusedRowID = nil
        flyoutRows = []
        return .closeFlyout
    }

    /// `Esc`: pops a pushed flyout level -> closes the flyout -> closes the panel.
    @discardableResult
    public func escape() -> KeyboardOutcome {
        if isFlyoutOpen {
            if hasPushedFlyoutLevel {
                return .popFlyoutLevel
            }
            isFlyoutOpen = false
            hasPushedFlyoutLevel = false
            flyoutFocusedRowID = nil
            flyoutRows = []
            return .closeFlyout
        }
        reset()
        return .closePanel
    }

    // MARK: Helpers

    private var activeRows: [NavigableRow] {
        isFlyoutOpen ? flyoutRows : mainRows
    }

    private var focusedEnabledRow: NavigableRow? {
        guard let id = focusedRowID else { return nil }
        return activeRows.first { $0.id == id && $0.isEnabled }
    }

    private func enabledIDs(in rows: [NavigableRow]) -> [String] {
        rows.filter(\.isEnabled).map(\.id)
    }

    private func move(direction: Int) -> KeyboardOutcome {
        let enabled = enabledIDs(in: activeRows)
        guard !enabled.isEmpty else { return .ignored }

        let nextID: String
        if let current = focusedRowID, let index = enabled.firstIndex(of: current) {
            let nextIndex = (index + direction + enabled.count) % enabled.count
            nextID = enabled[nextIndex]
        } else {
            nextID = direction > 0 ? enabled[0] : enabled[enabled.count - 1]
        }

        if isFlyoutOpen {
            flyoutFocusedRowID = nextID
            suspendedFlyoutFocusRowID = nil
        } else {
            mainFocusedRowID = nextID
        }
        return .movedFocus(rowID: nextID)
    }
}
