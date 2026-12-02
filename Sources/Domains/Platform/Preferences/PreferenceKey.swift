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
