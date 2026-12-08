import Platform
import Profiles

extension PreferenceKey where Value == String {
    /// Saved outbound routing mode (`rule`, `global`, or `direct`).
    public static var outboundMode: Self { Self("outboundMode", default: ProxyMode.rule.rawValue) }
}
