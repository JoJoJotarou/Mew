import Foundation

/// Bytes as DESIGN.md writes them everywhere, so the panel and the tables never disagree:
/// decimal units B, KB, MB, GB, TB, one decimal below 10 ("0 B", "13 KB", "1.2 MB").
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
        var value = Double(max(bytes, 0))
        var unit = 0
        while value.rounded() >= 1000, unit < Self.units.count - 1 {
            value /= 1000
            unit += 1
        }
        let hasDecimal = unit > 0 && (value * 10).rounded() < 100
        let number = value.formatted(.number.precision(.fractionLength(hasDecimal ? 1 : 0)).locale(locale))
        return "\(number) \(Self.units[unit])"
    }

    public func locale(_ locale: Locale) -> Self {
        Self(locale: locale)
    }

    private static let units = ["B", "KB", "MB", "GB", "TB"]
}

extension FormatStyle where Self == ByteCountStyle {
    /// DESIGN.md's byte count: `Text(bytes, format: .bytes)`.
    public static var bytes: ByteCountStyle { ByteCountStyle() }
}
