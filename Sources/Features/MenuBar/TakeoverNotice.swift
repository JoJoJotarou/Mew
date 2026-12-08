import DesignSystem
import SwiftUI

/// Inline status or error notice shown under the System Proxy / TUN Mode controls
/// when enabling or restoring traffic takeover requires user action or encounters an error.
public enum TakeoverNotice: Equatable, Sendable {
    case requiresHelperApproval
    case helperUnavailable
    case coreNotRunning
    case systemProxyFailed(String)
    case tunFailed(String)

    public var symbolName: String {
        switch self {
        case .requiresHelperApproval:
            "exclamationmark.triangle.fill"
        case .helperUnavailable, .coreNotRunning, .systemProxyFailed, .tunFailed:
            "exclamationmark.circle.fill"
        }
    }

    public var color: Color {
        switch self {
        case .requiresHelperApproval:
            Color(nsColor: Palette.warning)
        case .helperUnavailable, .coreNotRunning, .systemProxyFailed, .tunFailed:
            Color(nsColor: Palette.critical)
        }
    }

    public var localizedMessage: String {
        switch self {
        case .requiresHelperApproval:
            String(
                localized: "Allow Mew's helper in Login Items to enable traffic takeover.",
                bundle: .module
            )
        case .helperUnavailable:
            String(
                localized: "Privileged helper is unavailable. Reinstall Mew or check Login Items.",
                bundle: .module
            )
        case .coreNotRunning:
            String(
                localized: "Start the core before enabling System Proxy.",
                bundle: .module
            )
        case .systemProxyFailed(let detail):
            if detail.isEmpty {
                String(localized: "System Proxy change failed.", bundle: .module)
            } else {
                String(localized: "System Proxy failed: \(detail)", bundle: .module)
            }
        case .tunFailed(let detail):
            if detail.isEmpty {
                String(localized: "TUN Mode failed to start.", bundle: .module)
            } else {
                String(localized: "TUN Mode failed: \(detail)", bundle: .module)
            }
        }
    }
}
