import Foundation
import OSLog

/// Land or sea, from the bundled 0.25° mask. The mask is decoded on the first question
/// and kept for the rest of the process: the hero's map asks it once per dot.
enum WorldMap {
    /// O(1) after the first call. A mask that cannot be read leaves the whole map sea.
    static func isLand(_ point: GeoPoint) -> Bool {
        mask?.contains(point) ?? false
    }

    private static let mask: LandMask? = {
        do {
            return try LandMask(data: GeoResource.data("world-land", "bin"))
        } catch {
            Log.menuBar.error(
                "drawing the map as all sea: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }()
}
