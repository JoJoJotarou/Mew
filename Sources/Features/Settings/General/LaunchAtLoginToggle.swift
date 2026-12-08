import AppKit
import Platform
import SwiftUI

/// Launch at Login switch row with inline System Settings approval and failure states.
struct LaunchAtLoginToggle: View {
    let model: LaunchAtLoginModel

    var body: some View {
        VStack(alignment: .leading) {
            Toggle(
                isOn: Binding(
                    get: { model.status == .enabled },
                    set: { model.setEnabled($0) }
                )
            ) {
                Text("Launch at login", bundle: .module)
            }
            .disabled(model.status == .requiresApproval)

            if model.status == .requiresApproval {
                Text("Turned off in System Settings.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button {
                    model.openLoginItemsSettings()
                } label: {
                    Text("Open Login Items…", bundle: .module)
                }
            }

            if model.failed {
                Text("The login item could not be changed.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { model.refresh() }
        // Back from System Settings, the Settings window is still open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}

#if DEBUG
    #Preview {
        LaunchAtLoginToggle(model: LaunchAtLoginModel(service: MockLaunchAtLoginService(status: .requiresApproval)))
            .padding()
    }
#endif
