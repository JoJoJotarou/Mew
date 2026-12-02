import Foundation

/// A value a preference can hold: it converts to and from a property-list value, which is
/// what UserDefaults stores. `Bool`, `Int`, `Double`, `String`, `Data` and `Date` conform;
/// an enum with one of those as its raw value conforms with an empty extension, a
/// `Codable` type through `CodablePreferenceValue`.
public protocol PreferenceValue: Sendable {
    /// nil from a value that cannot be read back, such as one an older version wrote.
    init?(propertyListValue: Any)
    /// nil removes the stored value, so the key reads as its default.
    var propertyListValue: Any? { get }
}

private protocol PropertyListPrimitive: PreferenceValue {}

extension PropertyListPrimitive {
    public init?(propertyListValue: Any) {
        guard let value = propertyListValue as? Self else { return nil }
        self = value
    }

    public var propertyListValue: Any? { self }
}

extension Bool: PropertyListPrimitive {}
extension Int: PropertyListPrimitive {}
extension Double: PropertyListPrimitive {}
extension String: PropertyListPrimitive {}
extension Data: PropertyListPrimitive {}
extension Date: PropertyListPrimitive {}

extension PreferenceValue where Self: RawRepresentable, RawValue: PreferenceValue {
    public init?(propertyListValue: Any) {
        guard let rawValue = RawValue(propertyListValue: propertyListValue) else { return nil }
        self.init(rawValue: rawValue)
    }

    public var propertyListValue: Any? { rawValue.propertyListValue }
}

/// A `Codable` value stored as JSON `Data`. A stored value that no longer decodes reads as
/// the key's default.
public protocol CodablePreferenceValue: PreferenceValue, Codable {}

extension CodablePreferenceValue {
    public init?(propertyListValue: Any) {
        guard let data = propertyListValue as? Data,
            let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = value
    }

    public var propertyListValue: Any? {
        do {
            return try JSONEncoder().encode(self)
        } catch {
            assertionFailure("\(Self.self) does not encode as JSON: \(error)")
            return nil
        }
    }
}
