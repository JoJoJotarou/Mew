import Foundation
import Platform

/// How a node flyout orders its rows. One choice for every group and for 全局, remembered
/// across opens; each click on the sort button moves to the next.
enum NodeOrder: String, CaseIterable, Sendable, PreferenceValue {
    /// The subscription's own order.
    case subscription
    /// Fastest first; timeouts, then untested, last.
    case latency
    /// The system's standard compare, so "节点2" comes before "节点10".
    case name

    var next: Self {
        switch self {
        case .subscription: .latency
        case .latency: .name
        case .name: .subscription
        }
    }

    /// The sort button's icon: an SF Symbol, or for `.name` the drawn
    /// `AlphabeticalSortGlyph`, since every lettered symbol turns CJK in Chinese.
    var systemImage: String? {
        switch self {
        case .subscription: "arrow.up.arrow.down"
        case .latency: "timer"
        case .name: nil
        }
    }

    /// The order as a state: the footer's, and the sort button's tooltip and label.
    @MainActor var stateLabel: String {
        switch self {
        case .subscription: String(localized: "Default order", bundle: .module)
        case .latency: String(localized: "Sorted by delay", bundle: .module)
        case .name: String(localized: "Sorted by name", bundle: .module)
        }
    }

    /// `names` in this order. Equal rows keep their subscription order.
    @MainActor func sorted(_ names: [String], latency: (String) -> Latency?) -> [String] {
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

    /// Milliseconds ascending, then timeouts, then untested.
    private struct Rank: Comparable {
        let group: Int
        let milliseconds: Int

        init(_ latency: Latency?) {
            switch latency {
            case .milliseconds(let value): (group, milliseconds) = (0, value)
            case .timeout: (group, milliseconds) = (1, 0)
            case nil: (group, milliseconds) = (2, 0)
            }
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.group, lhs.milliseconds) < (rhs.group, rhs.milliseconds)
        }
    }
}

extension PreferenceKey where Value == NodeOrder {
    static var nodeOrder: Self { Self("panel.nodeOrder", default: .subscription) }
}
