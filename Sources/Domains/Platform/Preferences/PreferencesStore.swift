import Observation

/// Observable key-value store for app preferences. Implementations are `@Observable`, so
/// views and models reading `preferences[.key]` automatically refresh when any screen
/// updates that preference.
@MainActor
public protocol PreferencesStore: AnyObject, Observable {
    /// The stored value, or the key's default when none is stored or it cannot be read.
    subscript<Value>(key: PreferenceKey<Value>) -> Value { get set }
    /// Resets the preference to its default value.
    func removeValue<Value>(for key: PreferenceKey<Value>)
}
