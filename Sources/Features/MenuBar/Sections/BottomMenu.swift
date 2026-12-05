import AppKit
import SwiftUI

/// The panel's bottom: a short menu drawn like the last section of a macOS menu, with
/// inset dividers between its groups:
///
///     复制终端代理命令
///     内核          ›
///     ─────────────
///     检查更新…  1.2.0
///     设置…        ⌘,
///     ─────────────
///     退出 Mew     ⌘Q
///
/// A row's trailing accessory (the submenu chevron, the available version, a keyboard
/// shortcut) ends at the trailing gutter, like a macOS menu's. Its height never changes
/// (`height`), so only the middle grows, shrinks or scrolls.
struct BottomMenu: View {
    let model: MenuBarModel
    let checkForUpdates: () -> Void
    let openSettings: () -> Void
    let quit: () -> Void
    /// Closes the panel, for an action that hands over to another app.
    let dismiss: () -> Void
    /// Where the menu starts in the panel; changes with layout only.
    @State private var top = Top()

    private final class Top {
        var value: CGFloat = 0
    }

    static let verticalPadding: CGFloat = 6
    static let dividerSpacing: CGFloat = 4
    static let height =
        2 * verticalPadding + 5 * PanelMetrics.rowHeight + 2 * (1 + 2 * dividerSpacing)

    /// Where a submenu's row starts, from the menu's top: the submenus follow the copy row.
    static func rowOffset(of submenu: PanelSubmenu) -> CGFloat {
        verticalPadding + CGFloat(1 + submenu.rawValue) * PanelMetrics.rowHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            ActionRow(model: model, action: .copyProxyCommand, dismiss: dismiss, openSettings: openSettings)
            ForEach(PanelSubmenu.allCases, id: \.self) { submenu in
                submenuRow(submenu)
            }
            divider
            Button(action: checkForUpdates) {
                ListRow {
                    RowIcon(systemName: "arrow.down.circle")
                } title: {
                    Text("Check for Updates…", bundle: .module).font(PanelFont.row)
                }
                .overlay(alignment: .trailing) {
                    if let version = model.availableUpdate {
                        PanelBadge(text: Text(verbatim: version), tone: .accent)
                    }
                }
            }
            .buttonStyle(PanelRowButtonStyle())
            .accessibilityValue(model.availableUpdate.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
            menuRow("gearshape", Text("Settings…", bundle: .module), shortcut: .settings, action: openSettings)
            divider
            menuRow("power", Text("Quit Mew", bundle: .module), shortcut: .quit, action: quit)
        }
        .padding(.vertical, Self.verticalPadding)
        .frame(height: Self.height, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            top.value = minY
        }
    }

    private var divider: some View {
        Hairline()
            .padding(.vertical, Self.dividerSpacing)
    }

    private func menuRow(_ icon: String, _ title: Text, shortcut: PanelShortcut, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            ListRow {
                RowIcon(systemName: icon)
            } title: {
                title.font(PanelFont.row)
            }
            .overlay(alignment: .trailing) {
                Text(verbatim: shortcut.label)
                    .font(PanelFont.row)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PanelRowButtonStyle())
    }

    /// A row that opens its submenu, highlighted while the flyout shows, like a menu item
    /// whose submenu is open.
    private func submenuRow(_ submenu: PanelSubmenu) -> some View {
        let detail = MenuBarModel.Detail.menu(submenu)
        return Button {
            model.toggleDetail(detail, anchor: top.value + Self.rowOffset(of: submenu))
        } label: {
            ListRow(accessory: .chevron) {
                RowIcon(systemName: submenu.icon)
            } title: {
                submenu.title.font(PanelFont.row)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: model.detail == detail))
    }
}

/// The keys that act while the panel is open, as a macOS menu's key equivalents would:
/// the bottom menu shows each on its row, and `MenuBarController` handles them in the
/// panel and its flyout.
public enum PanelShortcut: CaseIterable, Sendable {
    /// ⌘, opens Settings.
    case settings
    /// ⌘Q quits Mew.
    case quit

    /// The key pressed with ⌘.
    var key: String {
        switch self {
        case .settings: ","
        case .quit: "q"
        }
    }

    /// As a macOS menu shows it.
    var label: String { "⌘" + key.uppercased() }

    /// The shortcut a key press makes: ⌘ alone (Caps Lock aside) with its key.
    public init?(charactersIgnoringModifiers characters: String?, modifierFlags: NSEvent.ModifierFlags) {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .command, let characters else { return nil }
        guard let shortcut = Self.allCases.first(where: { $0.key == characters.lowercased() }) else { return nil }
        self = shortcut
    }
}

/// The bottom menu's submenus: actions a person reaches for rarely, so the menu itself
/// stays short.
public enum PanelSubmenu: Int, Hashable, Sendable, CaseIterable {
    /// Acts on the running mihomo core: the first stop when connections misbehave.
    case core

    /// The submenu's actions in groups, a divider between each. A row the running config
    /// gives nothing to act on is left out rather than dimmed: it could never be used.
    func sections(in model: MenuBarModel) -> [[PanelAction]] {
        switch self {
        case .core:
            let resources = PrototypeData.coreResources(for: model.scenario)
            var updates: [PanelAction] = [.updateGeoData]
            if resources.ruleProvidersUpdatedAt != nil { updates.append(.updateRuleProviders) }
            if resources.proxyProvidersUpdatedAt != nil { updates.append(.updateProxyProviders) }
            var caches: [PanelAction] = [.clearDNSCache]
            if resources.usesFakeIP { caches.append(.clearFakeIPCache) }
            return [[.closeAllConnections, .restartCore], updates, caches, [.openLogsFolder]]
        }
    }

    func actions(in model: MenuBarModel) -> [PanelAction] {
        sections(in: model).flatMap(\.self)
    }

    var title: Text {
        switch self {
        case .core: Text("Core", bundle: .module)
        }
    }

    var icon: String {
        switch self {
        case .core: "cpu"
        }
    }
}

/// One action row, wherever it shows: the bottom menu, a submenu, the subscription flyout.
enum PanelAction: Hashable, CaseIterable {
    case copyProxyCommand
    case updateAllSubscriptions
    case addSubscriptionFromClipboard
    case manageSubscriptions
    case closeAllConnections
    case restartCore
    case updateGeoData
    case updateRuleProviders
    case updateProxyProviders
    case clearDNSCache
    case clearFakeIPCache
    case openLogsFolder

    /// The subscription flyout's actions, under its subscriptions.
    static let subscriptionActions: [PanelAction] = [
        .updateAllSubscriptions, .addSubscriptionFromClipboard, .manageSubscriptions,
    ]

    var title: Text {
        switch self {
        case .copyProxyCommand: Text("Copy Terminal Proxy Command", bundle: .module)
        case .updateAllSubscriptions: Text("Update All", bundle: .module)
        case .addSubscriptionFromClipboard: Text("Import from Clipboard", bundle: .module)
        case .manageSubscriptions: Text("Manage Subscriptions…", bundle: .module)
        case .closeAllConnections: Text("Close All Connections", bundle: .module)
        case .restartCore: Text("Restart Core", bundle: .module)
        case .updateGeoData: Text("Update GEO Database", bundle: .module)
        case .updateRuleProviders: Text("Update Rule Providers", bundle: .module)
        case .updateProxyProviders: Text("Update Proxy Providers", bundle: .module)
        case .clearDNSCache: Text("Clear DNS Cache", bundle: .module)
        case .clearFakeIPCache: Text("Clear Fake-IP Cache", bundle: .module)
        case .openLogsFolder: Text("Open Logs Folder", bundle: .module)
        }
    }

    /// The row's symbol; nil where no symbol clearly says what the row does. As in a macOS
    /// menu, a group of rows has symbols on all of them or on none, and a row without one
    /// keeps its title where the others' start.
    var icon: String? {
        switch self {
        case .copyProxyCommand: "terminal"
        case .updateAllSubscriptions: "arrow.clockwise"
        case .addSubscriptionFromClipboard: "plus"
        case .manageSubscriptions: "list.bullet"
        case .closeAllConnections: "xmark.circle"
        case .restartCore: "arrow.clockwise"
        case .updateGeoData, .updateRuleProviders, .updateProxyProviders, .clearDNSCache, .clearFakeIPCache: nil
        case .openLogsFolder: "folder"
        }
    }

    /// Works through the running core's API, so it waits while the core is stopped.
    var needsRunningCore: Bool {
        switch self {
        case .closeAllConnections, .updateRuleProviders, .updateProxyProviders, .clearDNSCache, .clearFakeIPCache:
            true
        case .copyProxyCommand, .updateAllSubscriptions, .addSubscriptionFromClipboard, .manageSubscriptions,
            .restartCore, .updateGeoData, .openLogsFolder:
            false
        }
    }
}

/// An action's row. Like a menu item, picking it closes the open flyout; one that hands
/// over to another app or window (the terminal, Finder, Settings) closes the panel too.
/// 更新全部 keeps the subscription flyout open, so its spinners show; 复制终端代理命令
/// reads 已复制 for a moment before the panel closes.
struct ActionRow: View {
    let model: MenuBarModel
    let action: PanelAction
    /// Closes the panel.
    let dismiss: () -> Void
    /// Closes the panel and opens Settings.
    let openSettings: () -> Void
    var iconPlacement = IconPlacement.centred

    /// Where the row's symbol sits in its column.
    enum IconPlacement {
        /// Centred in the icon column, as on the panel's own rows.
        case centred
        /// In a submenu flyout: at the column's leading edge, its ink on the gutter.
        case flyoutGutter
        /// In the subscription flyout: centred in its rail (`PanelMetrics.railWidth`) like
        /// the entries' usage rings, so the titles start where the names do.
        case subscriptionRail

        var columnWidth: CGFloat { self == .subscriptionRail ? PanelMetrics.railWidth : PanelMetrics.iconColumn }
    }

    var body: some View {
        let leads = iconPlacement == .flyoutGutter
        let width = iconPlacement.columnWidth
        Button {
            if action != .updateAllSubscriptions { model.closeDetail() }
            perform()
        } label: {
            ListRow(iconWidth: width) {
                if isConfirmingCopy {
                    RowIcon(systemName: "checkmark", color: .accentColor, leadsTheColumn: leads, columnWidth: width)
                } else if let icon = action.icon {
                    RowIcon(systemName: icon, leadsTheColumn: leads, columnWidth: width)
                } else {
                    // Holds the column open: an empty one would drop out of the row's stack.
                    Color.clear.frame(height: 1)
                }
            } title: {
                Group {
                    if isConfirmingCopy {
                        Text("Copied", bundle: .module)
                    } else {
                        action.title
                    }
                }
                .font(PanelFont.row)
            }
            // At the trailing gutter, where a macOS menu ends a shortcut, not inside the
            // accessory column the panel's rows keep for a chevron.
            .overlay(alignment: .trailing) {
                if let updatedAgo {
                    SubscriptionText.ago(updatedAgo)
                        .font(PanelFont.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle())
        .disabled(action.needsRunningCore && !model.isCoreRunning)
        .help(tooltip)
    }

    /// The copy row shows the command it copies; other rows have no tooltip.
    private var tooltip: String {
        action == .copyProxyCommand ? PrototypeData.terminalProxyCommand : ""
    }

    /// How long ago an update row's data was last updated: 3 天前 beside 更新 GEO 数据库.
    private var updatedAgo: SubscriptionText.Ago? {
        let resources = PrototypeData.coreResources(for: model.scenario)
        let since: Duration? =
            switch action {
            case .updateGeoData: resources.geoUpdatedAt
            case .updateRuleProviders: resources.ruleProvidersUpdatedAt
            case .updateProxyProviders: resources.proxyProvidersUpdatedAt
            default: nil
            }
        return since.map { SubscriptionText.Ago(model.now - $0) }
    }

    private var isConfirmingCopy: Bool {
        action == .copyProxyCommand && model.isProxyCommandCopied
    }

    private func perform() {
        switch action {
        case .copyProxyCommand:
            guard !model.isProxyCommandCopied else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(PrototypeData.terminalProxyCommand, forType: .string)
            model.confirmProxyCommandCopied(thenDismiss: dismiss)
        case .updateAllSubscriptions:
            model.updateAllSubscriptions()
        case .addSubscriptionFromClipboard:
            model.runPrototypeAction("add subscription from clipboard")
        case .manageSubscriptions:
            // Settings has no subscriptions pane yet; it opens on its first tab.
            openSettings()
        case .closeAllConnections:
            model.runPrototypeAction("close all connections")
        case .restartCore:
            model.runPrototypeAction("restart core")
        case .updateGeoData:
            model.runPrototypeAction("update GEO data")
        case .updateRuleProviders:
            model.runPrototypeAction("update rule providers")
        case .updateProxyProviders:
            model.runPrototypeAction("update proxy providers")
        case .clearDNSCache:
            model.runPrototypeAction("clear DNS cache")
        case .clearFakeIPCache:
            model.runPrototypeAction("clear fake-ip cache")
        case .openLogsFolder:
            model.runPrototypeAction("open logs folder")
            dismiss()
        }
    }
}
