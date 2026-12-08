/// A preference's key name and default value. Declare keys next to their owner as
/// computed static properties so call sites read `preferences[.appearance]`.
public struct PreferenceKey<Value: PreferenceValue>: Sendable {
    public let name: String
    public let defaultValue: Value

    public init(_ name: String, default defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }
}

extension PreferenceKey where Value == String {
    /// Selected Hero traffic chart style raw value (`HeroChartStyle.rawValue`, default `"curve"`).
    public static var heroChartStyle: Self { Self("panel.chartStyle", default: "curve") }

    #if DEBUG
        /// Debug-only Hero "Today" layout raw value (`HeroTodayLayout.rawValue`, default `"sideBySide"`).
        public static var heroLayout: Self { Self("panel.heroLayout", default: "sideBySide") }
    #endif
}
