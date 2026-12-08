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

    /// JSON-encoded `BypassNetworkConfig` shared by System Proxy and TUN mode.
    public static var bypassNetworksJSON: Self { Self("bypassNetworksJSON", default: "") }
}

extension PreferenceKey where Value == Bool {
    /// Whether System Proxy takeover should be restored on launch.
    public static var systemProxyEnabled: Self { Self("takeover.systemProxyEnabled", default: false) }

    /// Whether TUN Mode takeover should be restored on launch.
    public static var tunEnabled: Self { Self("takeover.tunEnabled", default: false) }
}
