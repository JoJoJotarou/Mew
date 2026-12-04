import Foundation

/// A point on the map in degrees: longitude east of Greenwich, latitude north of the
/// equator.
struct GeoPoint: Hashable, Sendable {
    var longitude: Double
    var latitude: Double

    /// The same longitude in −180..<180. The map's projection frames the Pacific on
    /// 0–360° coordinates, so 238.1° is the same place as −121.9°.
    var wrappedLongitude: Double {
        let remainder = longitude.truncatingRemainder(dividingBy: 360)
        if remainder >= 180 { return remainder - 360 }
        if remainder < -180 { return remainder + 360 }
        return remainder
    }
}
