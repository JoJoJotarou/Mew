/// The five Hero traffic chart styles specified by `DESIGN.md`.
public enum HeroChartStyle: String, CaseIterable, Sendable {
    case dotMatrix
    case curve
    case steps
    case pulse
    case flightArc
}

#if DEBUG
    /// Debug-only comparison layouts for Hero Today totals (Q4 acceptance on macOS).
    public enum HeroTodayLayout: String, CaseIterable, Sendable {
        /// Left = exit place title + subtitle, right = ↑ speed + today upload / ↓ speed + today download.
        case sideBySide
        /// Left = today total bytes + places subtitle, right = ↑ speed / ↓ speed.
        case todayPrimary
        /// Left = today total bytes + monochrome segmented exit bar (in Rule with ≥2 places), right = ↑ speed / ↓ speed.
        case todayWithBar
    }
#endif
