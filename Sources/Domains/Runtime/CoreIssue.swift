import Foundation

/// A machine-readable abnormal condition surfaced in the menu bar hero status line,
/// expandable issues flyout, and menu bar status icon.
///
/// `Runtime` is a non-UI domain with zero localization strings; `MenuBarFeature` maps
/// `kind` and `action` to localized user-facing titles, details, and action labels.
public struct CoreIssue: Identifiable, Equatable, Hashable, Sendable {
    /// Issue urgency; `.blocking` outranks `.warning` (`warning < blocking`).
    public enum Severity: Int, Comparable, Sendable {
        case warning = 0
        case blocking = 1

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// Subsystem that produced the issue.
    public enum Source: Equatable, Hashable, Sendable {
        case core
        case subscription
        case proxyGroup
    }

    /// Quick remediation action triggered from the Hero status line or issues flyout.
    public enum Action: Equatable, Hashable, Sendable {
        case openSettings
        case openSubscriptions
        case retrySubscriptionUpdate(id: String)
        case restartCore
    }

    /// Typed abnormal-state identifier so UI layers localize cleanly without fragile strings.
    public enum Kind: Equatable, Hashable, Sendable {
        case portInUse(port: UInt16)
        case invalidPort
        case profileReadFailed
        case profileCompositionFailed
        case coreStartFailed
        case subscriptionLoadFailed
        case subscriptionUpdateFailed(id: String, name: String)
        case subscriptionExpired(id: String, name: String)
        case subscriptionExhausted(id: String, name: String)
        case subscriptionExpiringSoon(id: String, name: String)
        case subscriptionLowTraffic(id: String, name: String)
        case activeGroupAllTimedOut(groupName: String)

        /// Deterministic identifier for SwiftUI `ForEach`, keyboard focus, and test assertions.
        public var defaultID: String {
            switch self {
            case .portInUse(let port):
                "core.portInUse.\(port)"
            case .invalidPort:
                "core.invalidPort"
            case .profileReadFailed:
                "core.profileReadFailed"
            case .profileCompositionFailed:
                "core.profileCompositionFailed"
            case .coreStartFailed:
                "core.startFailed"
            case .subscriptionLoadFailed:
                "subscription.loadFailed"
            case .subscriptionUpdateFailed(let id, _):
                "subscription.updateFailed.\(id)"
            case .subscriptionExpired(let id, _):
                "subscription.expired.\(id)"
            case .subscriptionExhausted(let id, _):
                "subscription.exhausted.\(id)"
            case .subscriptionExpiringSoon(let id, _):
                "subscription.expiringSoon.\(id)"
            case .subscriptionLowTraffic(let id, _):
                "subscription.lowTraffic.\(id)"
            case .activeGroupAllTimedOut(let groupName):
                "proxyGroup.allTimedOut.\(groupName)"
            }
        }
    }

    public let id: String
    public let severity: Severity
    public let source: Source
    public let kind: Kind
    public let action: Action?

    public init(
        id: String? = nil,
        severity: Severity,
        source: Source,
        kind: Kind,
        action: Action? = nil
    ) {
        self.id = id ?? kind.defaultID
        self.severity = severity
        self.source = source
        self.kind = kind
        self.action = action
    }

    /// Maps `CoreState` to blocking core issues.
    ///
    /// Intentional `.stopped`, `.starting`, and `.running` states produce no issues;
    /// only `.failed(let failure)` produces a `.blocking` `CoreIssue`.
    public static func from(coreState: CoreState) -> [CoreIssue] {
        guard case .failed(let failure) = coreState else { return [] }
        switch failure {
        case .process(.portInUse(let port, _)):
            return [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .portInUse(port: port),
                    action: .openSettings
                )
            ]
        case .samePort, .invalidPort:
            return [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .invalidPort,
                    action: .openSettings
                )
            ]
        case .profileReadFailed:
            return [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .profileReadFailed,
                    action: .openSubscriptions
                )
            ]
        case .compositionFailed:
            return [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .profileCompositionFailed,
                    action: .openSubscriptions
                )
            ]
        case .process, .verificationFailed:
            return [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .coreStartFailed,
                    action: .restartCore
                )
            ]
        }
    }

    /// Returns `issues` ordered with `.blocking` before `.warning`, preserving relative order
    /// within the same severity.
    public static func sorted(_ issues: [CoreIssue]) -> [CoreIssue] {
        issues.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.severity != rhs.element.severity {
                    return lhs.element.severity > rhs.element.severity
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
