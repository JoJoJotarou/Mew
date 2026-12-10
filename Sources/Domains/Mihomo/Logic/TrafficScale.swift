import Foundation

/// Shared log-scale throughput normalization for M2 Hero traffic charts and activity meters:
/// 2,000 B/s maps to `0` and 8,000,000 B/s maps to `1`.
public enum TrafficScale {
    public static let floor = log10(2_000.0)
    public static let ceiling = log10(8_000_000.0)

    /// Normalizes a throughput in bytes per second to `0...1` on a log10 scale.
    public static func level(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond > 0 else { return 0 }
        return min(max((log10(bytesPerSecond) - floor) / (ceiling - floor), 0), 1)
    }
}
