/// Light or dark for this app only, or whatever the Mac is set to.
public enum Appearance: String, CaseIterable, Sendable, PreferenceValue {
    case system
    case light
    case dark
}

extension PreferenceKey where Value == Appearance {
    public static var appearance: Self { Self("appearance", default: .system) }
}

/// Applies an appearance to the whole app. The choice itself is stored in `PreferencesStore`.
@MainActor
public protocol AppearanceService: AnyObject {
    func apply(_ appearance: Appearance)
}
