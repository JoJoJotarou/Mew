import DesignSystem
import SwiftUI

/// Grouped maintenance actions for the `Core ›` flyout, backed by live `MihomoClient`
/// endpoints and composed core state.
struct CoreFlyoutView: View {
    let model: MenuBarModel

    var body: some View {
        VStack(spacing: 0) {
            closeAllConnectionsRow
            actionRow(
                id: PanelRowID.coreRestart,
                icon: "arrow.clockwise",
                title: Text("Restart Core", bundle: .module),
                action: { model.requestRestartCore() }
            )

            sectionDivider

            geoUpdateRow
            if !model.httpRuleProviders.isEmpty {
                providerUpdateRow(
                    id: PanelRowID.coreUpdateRuleProviders,
                    title: Text("Update Rule Providers", bundle: .module),
                    status: model.ruleProvidersUpdateStatus,
                    updatedAt: model.ruleProvidersUpdatedAt,
                    action: { model.updateRuleProviders() }
                )
            }
            if !model.httpProxyProviders.isEmpty {
                providerUpdateRow(
                    id: PanelRowID.coreUpdateProxyProviders,
                    title: Text("Update Proxy Providers", bundle: .module),
                    status: model.proxyProvidersUpdateStatus,
                    updatedAt: model.proxyProvidersUpdatedAt,
                    action: { model.updateProxyProviders() }
                )
            }

            sectionDivider

            cacheFlushRow(
                id: PanelRowID.coreClearDNSCache,
                title: Text("Clear DNS Cache", bundle: .module),
                status: model.dnsCacheStatus,
                action: { model.clearDNSCache() }
            )
            if model.usesFakeIP {
                cacheFlushRow(
                    id: PanelRowID.coreClearFakeIPCache,
                    title: Text("Clear Fake-IP Cache", bundle: .module),
                    status: model.fakeIPCacheStatus,
                    action: { model.clearFakeIPCache() }
                )
            }

            sectionDivider

            actionRow(
                id: PanelRowID.coreOpenLogs,
                icon: "folder",
                title: Text("Open Logs Folder", bundle: .module),
                action: { model.requestOpenLogsFolder() }
            )
        }
    }

    private var sectionDivider: some View {
        Hairline()
            .padding(.vertical, FlyoutShellLayout.sectionDividerSpacing)
    }

    private var closeAllConnectionsRow: some View {
        let status = model.closeConnectionsStatus
        let isConfirmed = status == .confirmed
        return actionRow(
            id: PanelRowID.coreCloseConnections,
            icon: isConfirmed ? "checkmark" : "xmark.circle",
            iconColor: isConfirmed ? .accentColor : .secondary,
            title: isConfirmed
                ? Text("Closed", bundle: .module)
                : Text("Close All Connections", bundle: .module),
            trailing: {
                switch status {
                case .idle, .confirmed:
                    EmptyView()
                case .running:
                    SmallSpinner()
                case .failed:
                    Text("Failed", bundle: .module)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.critical))
                }
            },
            tooltip: failureTooltip(for: status),
            action: { model.closeAllConnections() }
        )
        .disabled(!model.isCoreRunning || status == .running)
    }

    private var geoUpdateRow: some View {
        let status = model.geoUpdateStatus
        return actionRow(
            id: PanelRowID.coreUpdateGeo,
            icon: nil,
            title: Text("Update GEO Database", bundle: .module),
            trailing: {
                switch status {
                case .running:
                    SmallSpinner()
                case .failed:
                    Text("Update failed", bundle: .module)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.critical))
                case .idle, .confirmed:
                    timestampLabel(model.geoUpdatedAt)
                }
            },
            tooltip: failureTooltip(for: status),
            action: { model.updateGeoData() }
        )
        .disabled(!model.isCoreRunning || status == .running)
    }

    private func providerUpdateRow(
        id: String,
        title: Text,
        status: CoreProviderUpdateStatus,
        updatedAt: Date?,
        action: @escaping () -> Void
    ) -> some View {
        let tooltip: String? =
            if case .failed(_, _, let detail) = status { detail } else { nil }
        return actionRow(
            id: id,
            icon: nil,
            title: title,
            trailing: {
                switch status {
                case .updating:
                    SmallSpinner()
                case .failed(let succeeded, let failed, _):
                    Text("\(succeeded) succeeded, \(failed) failed", bundle: .module)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.critical))
                case .idle:
                    timestampLabel(updatedAt)
                }
            },
            tooltip: tooltip,
            action: action
        )
        .disabled(!model.isCoreRunning || status == .updating)
    }

    private func cacheFlushRow(
        id: String,
        title: Text,
        status: CoreActionStatus,
        action: @escaping () -> Void
    ) -> some View {
        let isConfirmed = status == .confirmed
        return actionRow(
            id: id,
            icon: isConfirmed ? "checkmark" : nil,
            iconColor: isConfirmed ? .accentColor : .secondary,
            title: isConfirmed ? Text("Cleared", bundle: .module) : title,
            trailing: {
                switch status {
                case .idle, .confirmed:
                    EmptyView()
                case .running:
                    SmallSpinner()
                case .failed:
                    Text("Failed", bundle: .module)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.critical))
                }
            },
            tooltip: failureTooltip(for: status),
            action: action
        )
        .disabled(!model.isCoreRunning || status == .running)
    }

    private func actionRow(
        id: String,
        icon: String?,
        iconColor: Color = .secondary,
        title: Text,
        action: @escaping () -> Void
    ) -> some View {
        actionRow(
            id: id,
            icon: icon,
            iconColor: iconColor,
            title: title,
            trailing: { EmptyView() },
            tooltip: nil,
            action: action
        )
    }

    private func actionRow<Trailing: View>(
        id: String,
        icon: String?,
        iconColor: Color = .secondary,
        title: Text,
        @ViewBuilder trailing: () -> Trailing,
        tooltip: String?,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = model.keyboard.isFlyoutOpen && model.keyboard.flyoutFocusedRowID == id
        return Button(action: action) {
            HStack(spacing: Metrics.columnSpacing) {
                if let icon {
                    RowIcon(systemName: icon, color: iconColor)
                } else {
                    // Holds the leading icon column open so rows without symbols align with those that have them.
                    Color.clear.frame(width: Metrics.iconColumn, height: 1)
                }
                title
                    .font(Typography.row)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.columnSpacing)
                trailing()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .buttonStyle(PanelRowButtonStyle(isFocused: isFocused))
        .optionalHelp(tooltip)
        .optionalAccessibilityHint(tooltip)
    }

    @ViewBuilder
    private func timestampLabel(_ date: Date?) -> some View {
        if let date {
            CoreMaintenanceText.relativeTime(
                from: date,
                now: model.currentDate,
                languageIdentifier: model.languageIdentifier
            )
            .font(Typography.detail)
            .foregroundStyle(.secondary)
        } else {
            Text(verbatim: "—")
                .font(Typography.detail)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    private func failureTooltip(for status: CoreActionStatus) -> String? {
        if case .failed(let tooltip) = status { return tooltip }
        return nil
    }
}

extension View {
    @ViewBuilder
    fileprivate func optionalHelp(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            help(Text(verbatim: text))
        } else {
            self
        }
    }

    @ViewBuilder
    fileprivate func optionalAccessibilityHint(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            accessibilityHint(Text(verbatim: text))
        } else {
            self
        }
    }
}
