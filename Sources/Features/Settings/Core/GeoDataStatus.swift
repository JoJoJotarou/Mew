import Foundation

/// Typed failure reported when manually updating GEO databases from Settings.
public enum GeoUpdateError: Error, Equatable, Sendable {
    case unreachable(String)
    case timedOut
    case cancelled
    case unauthorized
    case rejected(status: Int, message: String?)
    case malformed(String)
}
