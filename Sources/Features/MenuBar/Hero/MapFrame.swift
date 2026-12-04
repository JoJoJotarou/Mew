import CoreGraphics
import SwiftUI

/// The part of the world the hero's map shows: the coordinate at the centre of the plot
/// and how many degrees one point spans each way. Equirectangular, so a frame is four
/// numbers and two frames blend by blending those (`animatableData`).
///
/// Points are fitted into the plot, the band under the hero's text; the map itself runs
/// on past the plot to the hero's edges.
struct MapFrame: Hashable, Sendable {
    var centerLongitude: Double
    var centerLatitude: Double
    var degreesPerPointX: Double
    var degreesPerPointY: Double

    /// Vertical over horizontal degrees per point: from a little taller than true (a
    /// latitude's degree is longer than a longitude's away from the equator) to squashed
    /// twice over, so a north–south route still fits the hero's wide band.
    static let aspectRange: ClosedRange<Double> = 0.8...2
    /// The narrowest view, so a short hop (Shanghai to Hong Kong) still reads as a map.
    static let minimumLongitudeSpan = 20.0

    /// The smallest frame that shows every point inside `plot` inset by `padding`, with
    /// at least `minimumLongitudeSpan` across the inset plot and an aspect in
    /// `aspectRange`. Longitudes are taken on the side of the first point that keeps the
    /// route short, so a Pacific crossing does not go round the world.
    static func fitting(_ points: [GeoPoint], in plot: CGRect, padding: CGSize) -> MapFrame {
        let unwrapped = unwrap(points)
        let longitudes = unwrapped.map(\.longitude)
        let latitudes = unwrapped.map(\.latitude)
        let west = longitudes.min() ?? 100
        let east = longitudes.max() ?? 140
        let south = latitudes.min() ?? 15
        let north = latitudes.max() ?? 40
        let width = max(Double(plot.width - padding.width * 2), 1)
        let height = max(Double(plot.height - padding.height * 2), 1)
        let midLatitude = (north + south) / 2

        var perPointX = max(east - west, minimumLongitudeSpan) / width
        let trueAspect = min(max(cos(midLatitude * .pi / 180), aspectRange.lowerBound), aspectRange.upperBound)
        let perPointY = max((north - south) / height, perPointX * trueAspect)
        // Too tall for the band even squashed: widen the view instead.
        if perPointY > perPointX * aspectRange.upperBound {
            perPointX = perPointY / aspectRange.upperBound
        }
        return MapFrame(
            centerLongitude: (west + east) / 2,
            centerLatitude: midLatitude,
            degreesPerPointX: perPointX,
            degreesPerPointY: perPointY
        )
    }

    /// Where a coordinate lands, the plot's centre being the frame's centre.
    func point(_ coordinate: GeoPoint, plot: CGRect) -> CGPoint {
        CGPoint(
            x: plot.midX + CGFloat(Self.nearest(coordinate.longitude, to: centerLongitude) - centerLongitude)
                / CGFloat(degreesPerPointX),
            y: plot.midY - CGFloat(coordinate.latitude - centerLatitude) / CGFloat(degreesPerPointY)
        )
    }

    func coordinate(at point: CGPoint, plot: CGRect) -> GeoPoint {
        GeoPoint(
            longitude: centerLongitude + Double(point.x - plot.midX) * degreesPerPointX,
            latitude: centerLatitude - Double(point.y - plot.midY) * degreesPerPointY
        )
    }

    var aspect: Double { degreesPerPointY / degreesPerPointX }

    /// Each longitude moved by whole turns to within half a turn of the first point's.
    private static func unwrap(_ points: [GeoPoint]) -> [GeoPoint] {
        guard let reference = points.first?.longitude else { return [] }
        return points.map { GeoPoint(longitude: nearest($0.longitude, to: reference), latitude: $0.latitude) }
    }

    private static func nearest(_ longitude: Double, to reference: Double) -> Double {
        var value = longitude
        while value - reference > 180 { value -= 360 }
        while value - reference < -180 { value += 360 }
        return value
    }
}

extension MapFrame: Animatable {
    /// Pans and zooms together: the centre and the scale blend at once.
    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get {
            AnimatablePair(
                AnimatablePair(centerLongitude, centerLatitude), AnimatablePair(degreesPerPointX, degreesPerPointY))
        }
        set {
            centerLongitude = newValue.first.first
            centerLatitude = newValue.first.second
            degreesPerPointX = newValue.second.first
            degreesPerPointY = newValue.second.second
        }
    }
}
