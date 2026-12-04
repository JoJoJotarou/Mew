import ServiceManagement
import SwiftUI

/// Three rows in the list row grammar, icon | title … control: the system proxy and TUN
/// switches, then the outbound mode. Only the controls take clicks and the rows never
/// highlight: a highlighted row reads as a menu item that acts on click, and the mode row
/// has three targets. An available update shows on the bottom menu's 检查更新… row, not here.
struct ControlsSection: View {
    @Bindable var model: MenuBarModel

    /// Fits 规则 / 全局 / 直连 and Rule / Global / Direct, the segments equally wide.
    static let modeControlWidth: CGFloat = 168

    var body: some View {
        VStack(spacing: 0) {
            controlRow(icon: "network") {
                Text("System Proxy", bundle: .module)
            } control: { label in
                Toggle(isOn: $model.isSystemProxyOn) { label }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            controlRow(icon: "shield.lefthalf.filled") {
                Text("TUN Mode", bundle: .module)
            } control: { label in
                Toggle(isOn: $model.isTunOn) { label }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            .disabled(model.tunNeedsApproval)
            if model.tunNeedsApproval {
                tunApproval
            }
            controlRow(icon: "arrow.triangle.branch") {
                Text("Outbound Mode", bundle: .module)
            } control: { label in
                PanelSegmentedControl(options: OutboundMode.allCases, selection: $model.mode, label: ModeName.text)
                    .frame(width: Self.modeControlWidth)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(label)
            }
        }
        .disabled(!model.isCoreRunning)
        .padding(.vertical, PanelMetrics.sectionSpacing)
    }

    /// A row like the menu rows below it: the icon column, the title at `titleInset`, and
    /// the control on the trailing gutter, where their chevrons end. The control carries
    /// the title as its accessibility label, so VoiceOver reads each control once.
    private func controlRow(
        icon: String,
        title: () -> Text,
        @ViewBuilder control: (Text) -> some View
    ) -> some View {
        let label = title()
        return HStack(spacing: PanelMetrics.columnSpacing) {
            RowIcon(systemName: icon)
            label
                .font(PanelFont.row)
                .lineLimit(1)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            control(label)
        }
        .frame(height: PanelMetrics.rowHeight)
        .padding(.horizontal, PanelMetrics.gutter)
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
