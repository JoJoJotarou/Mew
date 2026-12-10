import Foundation

/// Bytes as DESIGN.md writes them everywhere, so the panel and the tables never disagree:
/// binary (1024) units B, KB, MB, GB, TB, one decimal below 10 ("0 B", "13 KB", "1.2 MB").
///
/// The number follows the locale ("1,2 MB" in German); the unit stays English in every
/// language, which the system's `ByteCountFormatStyle` cannot do: it writes "512字节" and
/// "107.37 GB", and ignores `allowedUnits` below a kilobyte.
public struct ByteCountStyle: FormatStyle {
    public var locale: Locale

    public init(locale: Locale = .autoupdatingCurrent) {
        self.locale = locale
    }

    public func format(_ bytes: Int64) -> String {
        let parts = byteParts(bytes)
        return "\(parts.number) \(parts.unit)"
    }

    /// Splits `bytes` into a formatted number and English unit (`("1.2", "MB")`).
    public func byteParts(_ bytes: Int64) -> (number: String, unit: String) {
        let scaled = Self.scaled(Double(max(bytes, 0)))
        let number = scaled.value.formatted(
            .number.precision(.fractionLength(scaled.hasDecimal ? 1 : 0)).locale(locale))
        return (number, Self.units[scaled.unitIndex])
    }

    /// Splits a throughput in bytes per second into a formatted number and English "/s" unit
    /// (`("1.2", "MB/s")`), using the exact same rounding and unit steps as `format(_:)`.
    public func speedParts(_ bytesPerSecond: Int) -> (number: String, unit: String) {
        let scaled = Self.scaled(Double(max(bytesPerSecond, 0)))
        let number = scaled.value.formatted(
            .number.precision(.fractionLength(scaled.hasDecimal ? 1 : 0)).locale(locale))
        return (number, Self.speedUnits[scaled.unitIndex])
    }

    /// Formats a throughput in bytes per second (`"0 B/s"`, `"1.2 MB/s"`).
    public func formatSpeed(_ bytesPerSecond: Int) -> String {
        let parts = speedParts(bytesPerSecond)
        return "\(parts.number) \(parts.unit)"
    }

    public func locale(_ locale: Locale) -> Self {
        Self(locale: locale)
    }

    public static let speedUnits = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
    private static let units = ["B", "KB", "MB", "GB", "TB"]

    private static func scaled(_ rawValue: Double) -> (value: Double, unitIndex: Int, hasDecimal: Bool) {
        var value = rawValue
        var unit = 0
        while value.rounded() >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let hasDecimal = unit > 0 && (value * 10).rounded() < 100
        return (value, unit, hasDecimal)
    }
}

extension FormatStyle where Self == ByteCountStyle {
    /// DESIGN.md's byte count: `Text(bytes, format: .bytes)`.
    public static var bytes: ByteCountStyle { ByteCountStyle() }
}
