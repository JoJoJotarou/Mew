import Foundation
import Observation
import Platform

/// Stores preferences in `UserDefaults` under each key's name and tracks per-key writes
/// for `@Observable` consumers.
@MainActor
@Observable
public final class LivePreferencesStore: PreferencesStore {
    @ObservationIgnored private let defaults: UserDefaults
    private var revisions: [String: Int] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public subscript<Value>(key: PreferenceKey<Value>) -> Value {
        get {
            _ = revisions[key.name]
            return defaults.object(forKey: key.name).flatMap(Value.init(propertyListValue:)) ?? key.defaultValue
        }
        set {
            if let value = newValue.propertyListValue {
                defaults.set(value, forKey: key.name)
            } else {
                defaults.removeObject(forKey: key.name)
            }
            revisions[key.name, default: 0] &+= 1
        }
    }

    public func removeValue<Value>(for key: PreferenceKey<Value>) {
        defaults.removeObject(forKey: key.name)
        revisions[key.name, default: 0] &+= 1
    }
}
