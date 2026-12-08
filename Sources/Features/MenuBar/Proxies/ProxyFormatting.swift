import AppKit
import DesignSystem
import Mihomo
import SwiftUI

/// Proxy and group names are displayed verbatim as the provider wrote them.
/// Only mihomo's built-in `DIRECT` and `REJECT` policies are localized.
enum ProxyName {
    static let direct = "DIRECT"
    static let reject = "REJECT"
    static let builtInPolicies: Set<String> = [direct, reject, "REJECT-DROP", "PASS", "COMPATIBLE"]

    /// Display text: `DIRECT` and `REJECT` translated; every other name verbatim.
    static func text(_ name: String) -> Text {
        switch name {
        case direct: Text("Direct", bundle: .module)
        case reject: Text("Reject", bundle: .module)
        default: Text(verbatim: name)
        }
    }

    /// Plain string form of `text(_:)` for sorting, search matching, and joined captions.
    static func string(_ name: String) -> String {
        switch name {
        case direct: String(localized: "Direct", bundle: .module)
        case reject: String(localized: "Reject", bundle: .module)
        default: name
        }
    }

    /// Matches either the raw mihomo name or its localized display name.
    static func matches(_ member: String, query: String) -> Bool {
        member.localizedCaseInsensitiveContains(query) || string(member).localizedCaseInsensitiveContains(query)
    }
}

/// Measured delay of a proxy node or group pick.
public enum ProxyLatency: Hashable, Sendable {
    case milliseconds(Int)
    case timeout

    public enum Grade: Equatable, Sendable {
        case good
        case fair
        case warning
        case critical
    }

    public var grade: Grade {
        guard case .milliseconds(let value) = self else { return .critical }
        if value < 150 { return .good }
        if value < 300 { return .fair }
        return value < 600 ? .warning : .critical
    }

    var nsColor: NSColor {
        switch grade {
        case .good: Palette.good
        case .fair: Palette.fair
        case .warning: Palette.warning
        case .critical: Palette.critical
        }
    }

    var label: Text {
        switch self {
        case .milliseconds(let value): Text(verbatim: "\(value) ms")
        case .timeout: Text("Timeout", bundle: .module)
        }
    }

    static func from(history: [DelayPoint]) -> Self? {
        guard let last = history.last else { return nil }
        return last.delay > 0 ? .milliseconds(last.delay) : .timeout
    }
}

/// Group selection strategy supported by mihomo v1.19.
enum ProxyGroupKind: String, Hashable, Sendable {
    case select = "Selector"
    case urlTest = "URLTest"
    case fallback = "Fallback"
    case loadBalance = "LoadBalance"

    init?(mihomoType: String) {
        self.init(rawValue: mihomoType)
    }

    var badgeLetter: String {
        switch self {
        case .select: "S"
        case .urlTest: "U"
        case .fallback: "F"
        case .loadBalance: "L"
        }
    }

    var mihomoType: String { rawValue }

    var acceptsPick: Bool {
        self != .loadBalance
    }

    var canPin: Bool {
        self == .urlTest || self == .fallback
    }
}

extension ProxyNode {
    /// Non-empty pinned member name (`fixed`), normalizing `""` to `nil`.
    var pinnedMember: String? {
        guard let fixed, !fixed.isEmpty else { return nil }
        return fixed
    }

    /// Effective selected member: prefers `pinnedMember` over `now` so a pinned timed-out
    /// node remains highlighted even when mihomo reports an empty or stale `now`.
    var activeMember: String? {
        if let pinnedMember { return pinnedMember }
        guard let now, !now.isEmpty else { return nil }
        return now
    }
}
