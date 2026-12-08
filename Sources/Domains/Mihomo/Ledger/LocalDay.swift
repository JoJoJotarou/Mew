import Foundation

/// A local calendar day (`YYYY-MM-DD`) independent of wall-clock time within the day.
public struct LocalDay: Hashable, Comparable, Codable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, calendar: Calendar) {
        let gregorian = Self.gregorianCalendar(timeZone: calendar.timeZone)
        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            preconditionFailure("Gregorian calendar always produces year, month, and day")
        }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses a strict `"YYYY-MM-DD"` calendar date, rejecting malformed strings or invalid dates.
    public init?(dateString: String) {
        let parts = dateString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
            parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
            let year = Int(parts[0]),
            let month = Int(parts[1]),
            let day = Int(parts[2]),
            year >= 1,
            let utc = TimeZone(secondsFromGMT: 0)
        else { return nil }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = utc
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = gregorian.date(from: components) else { return nil }
        let roundTrip = gregorian.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else { return nil }

        self.year = year
        self.month = month
        self.day = day
    }

    /// Canonical `"YYYY-MM-DD"` representation used for file names and persistence.
    public var dateString: String {
        "\(Self.pad(year, width: 4))-\(Self.pad(month, width: 2))-\(Self.pad(day, width: 2))"
    }

    /// Returns the day offset by `days` in a Gregorian calendar with `calendar.timeZone`, or `nil` if invalid.
    public func adding(days: Int, calendar: Calendar) -> LocalDay? {
        let gregorian = Self.gregorianCalendar(timeZone: calendar.timeZone)
        guard let start = gregorian.date(from: DateComponents(year: year, month: month, day: day)),
            let shifted = gregorian.date(byAdding: .day, value: days, to: start)
        else { return nil }
        return LocalDay(date: shifted, calendar: gregorian)
    }

    static func gregorianCalendar(timeZone: TimeZone) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian
    }

    public static func < (lhs: LocalDay, rhs: LocalDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = LocalDay(dateString: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid local day string: \(raw)"
            )
        }
        self = parsed
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(dateString)
    }

    private static func pad(_ value: Int, width: Int) -> String {
        let raw = String(value)
        if raw.count >= width { return raw }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}
