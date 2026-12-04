import ServiceManagement
import SwiftUI

/// The two switches side by side and the mode control below them. An available update
/// shows on the bottom menu's 检查更新… row, not here.
struct ControlsSection: View {
    @Bindable var model: MenuBarModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                switchCell(icon: "network", isOn: $model.isSystemProxyOn) {
                    Text("System Proxy", bundle: .module)
                }
                switchCell(icon: "shield.lefthalf.filled", isOn: $model.isTunOn) {
                    Text("TUN Mode", bundle: .module)
                }
                .disabled(model.tunNeedsApproval)
            }
            .padding(.horizontal, PanelMetrics.gutter)
            .frame(height: PanelMetrics.controlRowHeight)
            if model.tunNeedsApproval {
                tunApproval
            }
            PanelSegmentedControl(options: OutboundMode.allCases, selection: $model.mode, label: ModeName.text)
                .padding(.horizontal, PanelMetrics.gutter)
                .padding(.top, 4)
        }
        .disabled(!model.isCoreRunning)
        .padding(.vertical, PanelMetrics.sectionSpacing)
    }

    /// Half a row: icon, label, then the switch at the half's trailing edge.
    private func switchCell(icon: String, isOn: Binding<Bool>, @ViewBuilder label: () -> Text) -> some View {
        HStack(spacing: 0) {
            RowIcon(systemName: icon)
                .padding(.trailing, PanelMetrics.columnSpacing)
            label()
                .font(PanelFont.row)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 6)
            Toggle(isOn: isOn, label: label)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .frame(maxWidth: .infinity)
    }

    private var tunApproval: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(PanelColor.fair)
            Text("Needs approval in System Settings", bundle: .module)
                .font(PanelFont.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                // The helper that runs TUN waits in Login Items & Extensions.
                SMAppService.openSystemSettingsLoginItems()
            } label: {
                Text("Approve…", bundle: .module)
            }
            .buttonStyle(PanelInlineButtonStyle(tint: PanelColor.fair))
        }
        .padding(.leading, PanelMetrics.gutter + PanelMetrics.titleInset)
        .padding(.trailing, PanelMetrics.gutter)
        .padding(.bottom, 2)
    }
}
