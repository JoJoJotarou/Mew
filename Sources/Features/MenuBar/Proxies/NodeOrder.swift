import Foundation
import Platform

/// How a group's node list orders regular nodes below the hairline.
public enum NodeOrder: String, CaseIterable, Sendable, PreferenceValue {
    /// Preserves the subscription's original order.
    case subscription
    /// Fastest delay first; timeouts, then untested nodes last.
    case latency
    /// Standard localized alphabetical order so "Node 2" precedes "Node 10".
    case name

    public var next: Self {
        switch self {
        case .subscription: .latency
        case .latency: .name
        case .name: .subscription
        }
    }

    /// SF Symbol name for the sort button, or `nil` when `AlphabeticalSortGlyph` is drawn.
    var systemImage: String? {
        switch self {
        case .subscription: "arrow.up.arrow.down"
        case .latency: "timer"
        case .name: nil
        }
    }

    /// Current sort state label for accessibility.
    @MainActor public var stateLabel: String {
        switch self {
        case .subscription: String(localized: "Default order", bundle: .module)
        case .latency: String(localized: "Sorted by delay", bundle: .module)
        case .name: String(localized: "Sorted by name", bundle: .module)
        }
    }

    /// Tooltip explaining that clicking cycles the sort order and showing the current state.
    @MainActor public var tooltipLabel: String {
        let current = stateLabel
        return String(localized: "Cycle sort order (\(current))", bundle: .module)
    }

    /// Sorts `names` according to this order, preserving original relative order on ties.
    @MainActor public func sorted(_ names: [String], latency: (String) -> ProxyLatency?) -> [String] {
        switch self {
        case .subscription:
            return names
        case .latency:
            let ranked = names.enumerated().map {
                (index: $0.offset, name: $0.element, rank: Rank(latency($0.element)))
            }
            return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.name)
        case .name:
            let titled = names.enumerated().map {
                (index: $0.offset, name: $0.element, title: ProxyName.string($0.element))
            }
            return titled.sorted {
                switch $0.title.localizedStandardCompare($1.title) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: $0.index < $1.index
                }
            }.map(\.name)
        }
    }

    private struct Rank: Comparable {
        let bucket: Int
        let milliseconds: Int

        init(_ latency: ProxyLatency?) {
            switch latency {
            case .milliseconds(let value): (bucket, milliseconds) = (0, value)
            case .timeout: (bucket, milliseconds) = (1, 0)
            case nil: (bucket, milliseconds) = (2, 0)
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.bucket, lhs.milliseconds) < (rhs.bucket, rhs.milliseconds)
        }
    }
}

extension PreferenceKey where Value == NodeOrder {
    /// Persisted node sort order in the proxy group node list.
    public static var nodeOrder: Self { Self("panel.nodeOrder", default: .subscription) }
}

extension PreferenceKey where Value == Int {
    /// Member count threshold at or above which the node search field is displayed.
    public static var nodeSearchThreshold: Self { Self("panel.nodeSearchThreshold", default: 10) }
}
