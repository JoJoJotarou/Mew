/// Real upload and download byte counts (never multiplied by subscription factors).
public struct TrafficBytes: Hashable, Codable, Sendable {
    public var upload: Int
    public var download: Int

    public static let zero = TrafficBytes(upload: 0, download: 0)

    public init(upload: Int, download: Int) {
        self.upload = upload
        self.download = download
    }

    public var total: Int { upload + download }

    public static func + (lhs: TrafficBytes, rhs: TrafficBytes) -> TrafficBytes {
        TrafficBytes(upload: lhs.upload + rhs.upload, download: lhs.download + rhs.download)
    }

    public static func += (lhs: inout TrafficBytes, rhs: TrafficBytes) {
        lhs.upload += rhs.upload
        lhs.download += rhs.download
    }
}

/// One local hour bucket (`0...23`) of traffic for a day.
public struct HourlyTraffic: Equatable, Codable, Sendable {
    public let hour: Int
    public let bytes: TrafficBytes

    public init(hour: Int, bytes: TrafficBytes) {
        self.hour = hour
        self.bytes = bytes
    }
}

/// Persisted and live-updated traffic ledger for a single local calendar day.
public struct DailyTrafficLedger: Equatable, Codable, Sendable {
    public let day: LocalDay
    /// Non-zero hourly byte totals keyed by local hour (`0...23`).
    public var hourly: [Int: TrafficBytes]
    /// Real byte totals keyed by exit proxy name (or `"DIRECT"`), excluding rejected exits.
    public var byExit: [String: TrafficBytes]

    public init(
        day: LocalDay,
        hourly: [Int: TrafficBytes] = [:],
        byExit: [String: TrafficBytes] = [:]
    ) {
        self.day = day
        self.hourly = hourly
        self.byExit = byExit
    }

    /// Total real bytes transferred across all hours of this day.
    public var total: TrafficBytes {
        hourly.values.reduce(.zero, +)
    }

    /// All 24 local hours (`0...23`) in order, filling quiet hours with `.zero`.
    public var hourlyBuckets: [HourlyTraffic] {
        (0..<24).map { hour in
            HourlyTraffic(hour: hour, bytes: hourly[hour] ?? .zero)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case day
        case hourly
        case byExit
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        day = try container.decode(LocalDay.self, forKey: .day)
        byExit = try container.decode([String: TrafficBytes].self, forKey: .byExit)

        let rawHourly = try container.decode([String: TrafficBytes].self, forKey: .hourly)
        var parsedHourly: [Int: TrafficBytes] = [:]
        parsedHourly.reserveCapacity(rawHourly.count)
        for (key, bytes) in rawHourly {
            guard let hour = Int(key), (0..<24).contains(hour) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .hourly,
                    in: container,
                    debugDescription: "Invalid hour key: \(key)"
                )
            }
            parsedHourly[hour] = bytes
        }
        hourly = parsedHourly
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(day, forKey: .day)
        let stringKeyedHourly = Dictionary(
            uniqueKeysWithValues: hourly.map { (String($0.key), $0.value) }
        )
        try container.encode(stringKeyedHourly, forKey: .hourly)
        try container.encode(byExit, forKey: .byExit)
    }
}

/// Errors thrown by `TrafficLedgerStore` implementations.
public enum TrafficLedgerError: Error, Equatable, Sendable {
    case unreadable(path: String, problem: String)
    case corrupt(path: String, problem: String)
    case unwritable(path: String, problem: String)
}

/// Persistence boundary for per-day traffic ledger files.
public protocol TrafficLedgerStore: Sendable {
    /// Returns `nil` when no ledger has been saved yet for `day`.
    func loadDay(_ day: LocalDay) throws(TrafficLedgerError) -> DailyTrafficLedger?
    /// Persists `ledger` atomically for `ledger.day`.
    func saveDay(_ ledger: DailyTrafficLedger) throws(TrafficLedgerError)
    /// Deletes persisted ledger files strictly older than `oldestDay`.
    func prune(keepingSince oldestDay: LocalDay) throws(TrafficLedgerError)
}
