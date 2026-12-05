import Foundation

struct MainWindowConnection: Identifiable, Sendable {
    let id: Int
    let host: String
    let app: String
    let rule: String
    let disposition: MainWindowRoute
    var downloadSpeed: Int
    var uploadSpeed: Int
    var downloadTotal: Int
    var uploadTotal: Int
    var durationSeconds: Int

    var chain: String { disposition.chain }
}

struct MainWindowRule: Identifiable, Sendable {
    let id: Int
    let type: String
    let payload: String
    let disposition: MainWindowRoute
    let hitCount: Int
    let isOwn: Bool

    var target: String { disposition.target }
    var source: String { isOwn ? String(localized: "Mine", bundle: .module) : PrototypeData.subscriptionName }
    var ruleSet: String? { type == "RULE-SET" ? payload : nil }
}

enum MainWindowRoute: Equatable, Sendable {
    case direct
    case reject
    case proxy(group: String, node: String)

    var target: String {
        switch self {
        case .direct: String(localized: "Direct", bundle: .module)
        case .reject: String(localized: "Reject", bundle: .module)
        case .proxy(let group, _): group
        }
    }

    var chain: String {
        if case .proxy(let group, let node) = self { return "\(group) → \(node)" }
        return target
    }

    var logTarget: String {
        switch self {
        case .direct: "DIRECT"
        case .reject: "REJECT"
        case .proxy(let group, let node): "\(group)[\(node)]"
        }
    }
}

struct MainWindowLog: Identifiable, Sendable {
    let id: Int
    let time: String
    let level: MainWindowLogLevel
    let message: String
}

enum MainWindowLogLevel: Sendable {
    case debug, info, warning, error

    var title: String {
        switch self {
        case .debug: String(localized: "Debug", bundle: .module)
        case .info: String(localized: "Info", bundle: .module)
        case .warning: String(localized: "Warning", bundle: .module)
        case .error: String(localized: "Error", bundle: .module)
        }
    }
}

enum MainWindowLogFilter: CaseIterable, Sendable {
    case all, info, warning, error

    var title: String {
        level?.title ?? String(localized: "All", bundle: .module)
    }

    var level: MainWindowLogLevel? {
        switch self {
        case .all: nil
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }
}
