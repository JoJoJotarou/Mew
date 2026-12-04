/// The system clock for `PlatformServices.clock`; only Live code reads real time.
public enum LiveClock {
    /// Keeps counting while the Mac sleeps, so a one-second tick after wake fires at once.
    public static func make() -> any Clock<Duration> {
        ContinuousClock()
    }
}
