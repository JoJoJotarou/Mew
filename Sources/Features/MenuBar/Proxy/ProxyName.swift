import SwiftUI

/// Proxy and group names are shown verbatim, exactly as the subscription gives them: no
/// flag, continent, line type or rate is split off. Only mihomo's own built-ins are
/// localized.
enum ProxyName {
    static let direct = "DIRECT"
    static let reject = "REJECT"
    static let builtIns: Set<String> = [direct, reject]
    /// Every built-in policy mihomo lets a group list beside its nodes.
    static let builtInPolicies: Set<String> = [direct, reject, "REJECT-DROP", "PASS", "COMPATIBLE"]

    /// Providers list account facts as fake nodes (`剩余流量：58.14 GB`, `官网：https://…`).
    /// They carry a full-width colon or a URL; no real node name does.
    static func isInfoEntry(_ name: String) -> Bool {
        name.contains("：") || name.contains("://")
    }

    /// The name as the panel shows it: DIRECT and REJECT in the app's language, anything
    /// else verbatim.
    static func text(_ name: String) -> Text {
        switch name {
        case direct: Text("Direct", bundle: .module)
        case reject: Text("Reject", bundle: .module)
        default: Text(verbatim: name)
        }
    }

    /// `text(_:)` as a plain string, for lines that join several names.
    static func string(_ name: String) -> String {
        switch name {
        case direct: String(localized: "Direct", bundle: .module)
        case reject: String(localized: "Reject", bundle: .module)
        default: name
        }
    }
}
