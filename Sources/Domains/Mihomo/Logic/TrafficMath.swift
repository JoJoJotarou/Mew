enum TrafficMath {
    static func durationSeconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    /// Cumulative counter delta since `before`. A newly seen counter moved all its bytes in this
    /// interval; a counter that decreased indicates a new connection under a reused identifier.
    static func byteDelta(_ value: Int, since before: Int?) -> Int {
        guard let before, value >= before else { return max(value, 0) }
        return value - before
    }
}
