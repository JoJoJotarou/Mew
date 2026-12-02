#if DEBUG
    import Foundation
    import Observation

    /// In-memory `PreferencesStore` for tests, previews and `UI_TESTING=1`. Validates
    /// property-list serializability so values that would crash `UserDefaults` fail fast.
    @MainActor
    @Observable
    public final class MockPreferencesStore: PreferencesStore {
        private var values: [String: Any]

        /// `values` keyed by preference name as property-list values, e.g. `["appearance": "dark"]`.
        public init(values: [String: Any] = [:]) {
            self.values = values
        }

        public subscript<Value>(key: PreferenceKey<Value>) -> Value {
            get { values[key.name].flatMap(Value.init(propertyListValue:)) ?? key.defaultValue }
            set {
                let plistValue = newValue.propertyListValue
                if let plistValue {
                    precondition(
                        PropertyListSerialization.propertyList(plistValue, isValidFor: .binary),
                        "\(Value.self) produced an invalid property-list value"
                    )
                }
                values[key.name] = plistValue
            }
        }

        public func removeValue<Value>(for key: PreferenceKey<Value>) {
            values[key.name] = nil
        }
    }
#endif
