import DesignSystem
import SwiftUI

/// Fixed-height bottom menu of the panel:
///
///     Copy Terminal Proxy Command
///     Core                        ›
///     ─────────────────────────────
///     Check for Updates…      1.2.0
///     Settings…                  ⌘,
///     ─────────────────────────────
///     Quit Mew                   ⌘Q
struct BottomMenuSection: View {
    let model: MenuBarModel

    static let verticalPadding = Metrics.sectionSpacing
    static let dividerSpacing: CGFloat = 4
    static let height =
        2 * verticalPadding + 5 * Metrics.rowHeight + 2 * (1 + 2 * dividerSpacing)

    var body: some View {
        VStack(spacing: 0) {
            copyProxyCommandRow
            coreSubmenuRow
            divider
            checkForUpdatesRow
            shortcutRow(
                id: PanelRowID.settings,
                icon: "gearshape",
                title: Text("Settings…", bundle: .module),
                shortcut: .settings,
                action: { model.requestOpenSettings() }
            )
            divider
            shortcutRow(
                id: PanelRowID.quit,
                icon: "power",
                title: Text("Quit Mew", bundle: .module),
                shortcut: .quit,
                action: { model.requestQuit() }
            )
        }
        .padding(.vertical, Self.verticalPadding)
        .frame(height: Self.height, alignment: .top)
    }

    private var divider: some View {
        Hairline()
            .padding(.vertical, Self.dividerSpacing)
    }

    private var copyProxyCommandRow: some View {
        let isCopied = model.isProxyCommandCopied
        let isFocused = isMainRowFocused(PanelRowID.copyProxyCommand)
        return Button {
            model.copyTerminalProxyCommand()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(
                    systemName: isCopied ? "checkmark" : "terminal",
                    color: isCopied ? .accentColor : .secondary
                )
                Group {
                    if isCopied {
                        Text("Copied", bundle: .module)
                    } else {
                        Text("Copy Terminal Proxy Command", bundle: .module)
                    }
                }
                .font(Typography.row)
                .foregroundStyle(.primary)
                .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .help(Text(verbatim: model.terminalProxyCommand))
        .accessibilityValue(isCopied ? Text("Copied", bundle: .module) : Text(verbatim: ""))
    }

    private var coreSubmenuRow: some View {
        let isOpen = model.activeFlyout?.kind == .core
        let isFocused = isMainRowFocused(PanelRowID.core)
        return Button {
            model.toggleFlyout(.core, anchorOffset: model.rowAnchor(for: PanelRowID.core))
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "cpu")
                Text("Core", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
                DisclosureChevron()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isOpen: isOpen, isFocused: isFocused))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(PanelRowID.core, topOffset: minY)
        }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(isOpen ? Text("Expanded", bundle: .module) : Text(verbatim: ""))
        .accessibilityHint(Text("Opens core maintenance actions", bundle: .module))
    }

    private var checkForUpdatesRow: some View {
        let isFocused = isMainRowFocused(PanelRowID.checkForUpdates)
        let version = model.availableUpdateVersion
        return Button {
            model.requestCheckForUpdates()
        } label: {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: "arrow.down.circle")
                Text("Check for Updates…", bundle: .module)
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
                if let version {
                    PanelBadge(text: Text(verbatim: version), tone: .accent)
                }
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .disabled(!model.canCheckForUpdates)
        .accessibilityValue(version.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
    }

    private func shortcutRow(
        id: String,
        icon: String,
        title: Text,
        shortcut: PanelShortcut,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = isMainRowFocused(id)
        return Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                RowIcon(systemName: icon)
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
                Text(verbatim: shortcut.label)
                    .font(Typography.row)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
    }

    private func isMainRowFocused(_ id: String) -> Bool {
        !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == id
    }
}
