import Foundation

/// Bytes per second each way at one tick.
struct TrafficSample: Hashable, Sendable {
    var upload: Double
    var download: Double

    static let zero = TrafficSample(upload: 0, download: 0)
}

/// Every chart style draws speed on this one log scale, so a 12 KB/s upload and a
/// 1.3 MB/s download are both visible: 2 KB/s is 0, 8 MB/s is 1.
enum TrafficScale {
    private static let floor = log10(2_000.0)
    private static let ceiling = log10(8_000_000.0)

    static func level(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond > 0 else { return 0 }
        return min(max((log10(bytesPerSecond) - floor) / (ceiling - floor), 0), 1)
    }

    static let units = ["B/s", "KB/s", "MB/s", "GB/s"]

    /// ("12", "KB/s"), ("1.3", "MB/s"): decimal units, one decimal below 10. Both choices
    /// go by the number as shown, rounded: 999.6 B/s reads "1.0 KB/s" and 9,999 B/s "10 KB/s",
    /// so the number never needs more than three digits.
    static func parts(_ bytesPerSecond: Double) -> (number: String, unit: String) {
        var value = max(bytesPerSecond, 0)
        var unit = 0
        while value.rounded() >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let hasDecimal = unit > 0 && (value * 10).rounded() < 100
        return (String(format: hasDecimal ? "%.1f" : "%.0f", value), units[unit])
    }
}

/// Simulated traffic for the prototype: browsing comes in bursts, so the walk switches
/// between busy seconds (around the mock's 1.3 MB/s) and quiet ones (around 90 KB/s).
/// Seeded, so renders and tests see the same numbers on every run.
struct TrafficSimulator {
    /// Seconds of history: enough for the dot matrix's 5 pt columns across the 360 pt
    /// panel, so no column is left without a sample.
    static let historyLength = 72

    private var random: SplitMix64
    private var isBusy = true
    private var logDownload: Double
    private var logUpload: Double

    init(seed: UInt64 = 0x4D65_77) {
        random = SplitMix64(seed: seed)
        logDownload = log(PrototypeData.currentTraffic.download)
        logUpload = log(PrototypeData.currentTraffic.upload)
    }

    /// A full minute of history that ends on the mock's current speeds.
    mutating func history() -> [TrafficSample] {
        var samples = (1..<Self.historyLength).map { _ in next() }
        samples.append(PrototypeData.currentTraffic)
        isBusy = true
        logDownload = log(PrototypeData.currentTraffic.download)
        logUpload = log(PrototypeData.currentTraffic.upload)
        return samples
    }

    mutating func next() -> TrafficSample {
        if random.unit() < (isBusy ? 0.12 : 0.2) { isBusy.toggle() }
        let downloadTarget = log(isBusy ? PrototypeData.currentTraffic.download : 90_000)
        let uploadTarget = log(isBusy ? PrototypeData.currentTraffic.upload : 4_000)
        logDownload += 0.35 * (downloadTarget - logDownload) + 0.3 * random.symmetric()
        logUpload += 0.35 * (uploadTarget - logUpload) + 0.4 * random.symmetric()
        // Now and then an upload bursts: a photo, a message with an attachment.
        let uploadBurst = random.unit() < 0.08 ? 2.0 : 0
        return TrafficSample(upload: exp(logUpload + uploadBurst), download: exp(logDownload))
    }

}

/// Small, fast, seedable generator (Steele et al.); deterministic across runs.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func unit() -> Double {
        Double(nextUInt64() >> 11) / Double(1 << 53)
    }

    /// Uniform in -1..<1.
    mutating func symmetric() -> Double {
        unit() * 2 - 1
    }
}
