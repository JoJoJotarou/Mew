/// One message of mihomo's `traffic` WebSocket stream.
public struct TrafficSample: Equatable, Sendable, Decodable {
    /// Bytes per second since the previous message.
    public let up: Int
    public let down: Int
    /// Bytes since the core started.
    public let upTotal: Int
    public let downTotal: Int

    public static let zero = TrafficSample(up: 0, down: 0, upTotal: 0, downTotal: 0)

    public init(up: Int, down: Int, upTotal: Int, downTotal: Int) {
        self.up = up
        self.down = down
        self.upTotal = upTotal
        self.downTotal = downTotal
    }
}

/// One message of mihomo's `memory` WebSocket stream.
public struct MemorySample: Equatable, Sendable, Decodable {
    /// Resident memory in bytes.
    public let inuse: Int
    /// mihomo's `oslimit`; 0 on every platform.
    public let oslimit: Int

    public init(inuse: Int, oslimit: Int) {
        self.inuse = inuse
        self.oslimit = oslimit
    }
}

/// One message of mihomo's `logs` WebSocket stream.
public struct LogMessage: Equatable, Sendable, Decodable {
    /// mihomo's log level as the string it sent; `level` interprets it.
    public let type: String
    public let payload: String

    public init(type: String, payload: String) {
        self.type = type
        self.payload = payload
    }

    public var level: Level { Level(type: type) }

    /// The levels this build knows. A core that adds one keeps decoding, as `.other`.
    public enum Level: Hashable, Sendable {
        case debug
        case info
        case warning
        case error
        /// A level mihomo sent that this build does not name, kept as its string.
        case other(String)

        public init(type: String) {
            switch type {
            case "debug": self = .debug
            case "info": self = .info
            case "warning": self = .warning
            case "error": self = .error
            default: self = .other(type)
            }
        }
    }
}

extension LogMessage.Level {
    /// Verbosity order matching mihomo's `/logs?level=` filtering: smaller means more verbose.
    /// `.other` is placed alongside `.info` so broader levels such as `.debug` still subsume it.
    var verbosityRank: Int {
        switch self {
        case .debug: 0
        case .info, .other: 1
        case .warning: 2
        case .error: 3
        }
    }

    var selectionOrderKey: (Int, Int, String) {
        switch self {
        case .debug: (0, 0, "")
        case .info: (1, 0, "")
        case .other(let name): (1, 1, name)
        case .warning: (2, 0, "")
        case .error: (3, 0, "")
        }
    }

    func includes(_ messageLevel: Self) -> Bool {
        if case .other(let subscribed) = self, case .other(let incoming) = messageLevel {
            return subscribed == incoming
        }
        return messageLevel.verbosityRank >= verbosityRank
    }
}
