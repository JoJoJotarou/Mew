/// A point in degrees: longitude east of Greenwich, latitude north of the equator.
public struct ZoneLocation: Hashable, Sendable {
    public let longitude: Double
    public let latitude: Double

    public init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }
}

public enum TimeZoneLocationError: Error, Equatable {
    /// The system's zone table could not be read.
    case unreadable(path: String, reason: String)
}

/// Where this Mac is, roughly: the principal city of its time zone, from the system's
/// zone table. The hero's map draws 本机 there, without asking for Location Services.
public protocol TimeZoneLocationService: Sendable {
    /// nil when the table does not list the Mac's zone (UTC, Etc/GMT+8).
    func currentLocation() throws(TimeZoneLocationError) -> ZoneLocation?
}

/// The IANA zone.tab format: `CC<TAB>±DDMM±DDDMM<TAB>Area/City<TAB>comment`, `#` comments.
public enum ZoneTab {
    /// Zone identifier → its principal city. Lines that do not parse are skipped: the
    /// table is the system's, and one odd line should not hide the rest.
    public static func parse(_ text: String) -> [String: ZoneLocation] {
        var table: [String: ZoneLocation] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3, let location = iso6709(String(fields[1])) else { continue }
            table[String(fields[2])] = location
        }
        return table
    }

    /// An ISO 6709 point such as `+3114+12128` or `-0647+03917`, latitude first.
    static func iso6709(_ text: String) -> ZoneLocation? {
        let characters = Array(text)
        guard let split = characters.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }),
            let latitude = degrees(String(characters[..<split]), degreeDigits: 2),
            let longitude = degrees(String(characters[split...]), degreeDigits: 3)
        else { return nil }
        return ZoneLocation(longitude: longitude, latitude: latitude)
    }

    /// `±DDMM`, `±DDMMSS`, `±DDDMM` or `±DDDMMSS` to signed degrees.
    private static func degrees(_ text: String, degreeDigits: Int) -> Double? {
        guard let sign = text.first, sign == "+" || sign == "-" else { return nil }
        let digits = text.dropFirst()
        guard digits.count == degreeDigits + 2 || digits.count == degreeDigits + 4,
            digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
            let whole = Double(digits.prefix(degreeDigits)),
            let minutes = Double(digits.dropFirst(degreeDigits).prefix(2))
        else { return nil }
        let seconds = digits.count == degreeDigits + 4 ? Double(digits.suffix(2)) ?? 0 : 0
        let value = whole + minutes / 60 + seconds / 3600
        return sign == "-" ? -value : value
    }
}
