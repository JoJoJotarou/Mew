import CoreGraphics
import DesignSystem
import SwiftUI

/// Equirectangular map viewport framing the approximate home coordinate and active/standby exits
/// inside the Hero plot band while unwrapping Pacific crossings to take the short route.
struct MapFrame: Hashable, Sendable {
    var centerLongitude: Double
    var centerLatitude: Double
    var degreesPerPointX: Double
    var degreesPerPointY: Double

    /// Vertical over horizontal degrees per point: from slightly taller than true to squashed
    /// 2× so north–south routes fit inside the Hero's wide band.
    static let aspectRange: ClosedRange<Double> = 0.8...2.0
    /// Minimum horizontal span so short hops (e.g. Shenzhen -> Hong Kong) still read as a map.
    static let minimumLongitudeSpan = 20.0

    static func fitting(_ points: [GeoCoordinate], in plot: CGRect, padding: CGSize) -> MapFrame {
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

    /// Projects `coordinate` onto screen space using the longitude turn nearest `centerLongitude`.
    func point(_ coordinate: GeoCoordinate, plot: CGRect) -> CGPoint {
        CGPoint(
            x: plot.midX + CGFloat(Self.nearest(coordinate.longitude, to: centerLongitude) - centerLongitude)
                / CGFloat(degreesPerPointX),
            y: plot.midY - CGFloat(coordinate.latitude - centerLatitude) / CGFloat(degreesPerPointY)
        )
    }

    /// Inverse projection from a dot's screen center back to geographic coordinates for `WorldMap.isLand`.
    func coordinate(at point: CGPoint, plot: CGRect) -> GeoCoordinate {
        GeoCoordinate(
            longitude: centerLongitude + Double(point.x - plot.midX) * degreesPerPointX,
            latitude: centerLatitude - Double(point.y - plot.midY) * degreesPerPointY
        )
    }

    private static func unwrap(_ points: [GeoCoordinate]) -> [GeoCoordinate] {
        guard let reference = points.first?.longitude else { return [] }
        return points.map {
            GeoCoordinate(longitude: nearest($0.longitude, to: reference), latitude: $0.latitude)
        }
    }

    private static func nearest(_ longitude: Double, to reference: Double) -> Double {
        var value = longitude
        while value - reference > 180 { value -= 360 }
        while value - reference < -180 { value += 360 }
        return value
    }
}

extension MapFrame: Animatable {
    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get {
            AnimatablePair(
                AnimatablePair(centerLongitude, centerLatitude),
                AnimatablePair(degreesPerPointX, degreesPerPointY)
            )
        }
        set {
            centerLongitude = newValue.first.first
            centerLatitude = newValue.first.second
            degreesPerPointX = newValue.second.first
            degreesPerPointY = newValue.second.second
        }
    }
}

/// Precomputed land/sea classification for every dot of one `MapFrame`, so the 30fps
/// packet animation never queries `WorldMap.isLand` or projects coordinates.
private struct MapDotGrid: Equatable {
    struct Dot: Equatable {
        let center: CGPoint
        let isLand: Bool
    }

    let size: CGSize
    let frame: MapFrame
    let dots: [Dot]

    static let pitch: CGFloat = 5
    static let radius: CGFloat = 1.05

    init(size: CGSize, plot: CGRect, frame: MapFrame) {
        self.size = size
        self.frame = frame
        var dots: [Dot] = []
        dots.reserveCapacity(Int(size.width / Self.pitch + 1) * Int(size.height / Self.pitch + 1))
        var y = Self.pitch / 2
        while y < size.height {
            var x = Self.pitch / 2
            while x < size.width {
                let center = CGPoint(x: x, y: y)
                let coordinate = frame.coordinate(at: center, plot: plot)
                dots.append(Dot(center: center, isLand: WorldMap.isLand(coordinate)))
                x += Self.pitch
            }
            y += Self.pitch
        }
        self.dots = dots
    }
}

/// Full-bleed offline dot-matrix world map backed by Natural Earth (`WorldMap.isLand`),
/// framed on `This Mac` and active/standby exits with smooth pan/zoom and flowing route packets.
struct FlightArcMap: View {
    let home: GeoCoordinate
    let routes: [HeroMapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool
    var hasDownloadTraffic: Bool = true
    var hasUploadTraffic: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let panZoomDuration = 0.6
    static let plotPadding = CGSize(width: 44, height: 14)
    static let bottomFeatherInset: CGFloat = 14

    static func plotRect(in size: CGSize) -> CGRect {
        let top: CGFloat = 84
        let bottom = max(size.height - bottomFeatherInset, top + 1)
        return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
    }

    static func targetFrame(home: GeoCoordinate, routes: [HeroMapRoute], in size: CGSize) -> MapFrame {
        let points = [home] + routes.map(\.coordinate)
        return MapFrame.fitting(points, in: plotRect(in: size), padding: plotPadding)
    }

    static func showsPackets(
        isStopped: Bool,
        routes: [HeroMapRoute],
        hasDownloadTraffic: Bool,
        hasUploadTraffic: Bool
    ) -> Bool {
        !isStopped && (hasDownloadTraffic || hasUploadTraffic) && routes.contains(where: { !$0.isStandby })
    }

    var body: some View {
        GeometryReader { proxy in
            let target = Self.targetFrame(home: home, routes: routes, in: proxy.size)
            AnimatedFlightMap(
                frame: target,
                home: home,
                routes: routes,
                legibility: legibility,
                isStopped: isStopped,
                hasDownloadTraffic: hasDownloadTraffic,
                hasUploadTraffic: hasUploadTraffic,
                isAnimated: !reduceMotion
            )
            .animation(reduceMotion ? nil : .smooth(duration: Self.panZoomDuration), value: target)
        }
        .frame(height: Metrics.heroHeight)
    }
}

/// Animates `MapFrame` smoothly while isolating the static dot-grid canvas from the 30fps packet layer.
private struct AnimatedFlightMap: View, Animatable {
    var frame: MapFrame
    let home: GeoCoordinate
    let routes: [HeroMapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool
    let hasDownloadTraffic: Bool
    let hasUploadTraffic: Bool
    let isAnimated: Bool

    private static let packetPeriod = 2.4

    var animatableData: MapFrame.AnimatableData {
        get { frame.animatableData }
        set { frame.animatableData = newValue }
    }

    var body: some View {
        ZStack {
            StaticFlightMapLayer(
                frame: frame,
                home: home,
                routes: routes,
                legibility: legibility,
                isStopped: isStopped
            )
            if FlightArcMap.showsPackets(
                isStopped: isStopped,
                routes: routes,
                hasDownloadTraffic: hasDownloadTraffic,
                hasUploadTraffic: hasUploadTraffic
            ) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isAnimated)) { timeline in
                    let phase =
                        isAnimated
                        ? timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: Self.packetPeriod) / Self.packetPeriod
                        : 0.5
                    Canvas { context, size in
                        let plot = FlightArcMap.plotRect(in: size)
                        RouteGeometry(
                            plot: plot, frame: frame, home: home, routes: routes, legibility: legibility
                        )
                        .drawPackets(
                            &context,
                            phase: phase,
                            legibility: legibility,
                            hasDownloadTraffic: hasDownloadTraffic,
                            hasUploadTraffic: hasUploadTraffic
                        )
                    }
                }
            }
        }
    }
}

/// Draws the Natural Earth dot-grid land mask, curved route arcs, endpoint markers, and labels.
/// Independent of `TimelineView`, so steady packet motion never redraws the dot matrix.
private struct StaticFlightMapLayer: View, Equatable {
    let frame: MapFrame
    let home: GeoCoordinate
    let routes: [HeroMapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool

    var body: some View {
        Canvas { context, size in
            let plot = FlightArcMap.plotRect(in: size)
            let grid = MapDotGrid(size: size, plot: plot, frame: frame)
            Self.drawDots(&context, grid: grid, legibility: legibility)
            let geometry = RouteGeometry(
                plot: plot, frame: frame, home: home, routes: routes, legibility: legibility
            )
            geometry.drawRoutes(&context, legibility: legibility, isStopped: isStopped)
            geometry.drawEndpoints(&context, legibility: legibility, isStopped: isStopped)
            if !isStopped {
                geometry.drawLabels(&context, size: size, legibility: legibility)
            }
        }
    }

    private static func drawDots(_ context: inout GraphicsContext, grid: MapDotGrid, legibility: HeroLegibility) {
        let r = MapDotGrid.radius
        for dot in grid.dots {
            let fade = legibility.factor(at: dot.center, fadesAtBottom: true)
            let opacity = (dot.isLand ? 0.28 : 0.055) * fade
            guard opacity > 0.002 else { continue }
            let rect = CGRect(x: dot.center.x - r, y: dot.center.y - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: rect), with: .color(Color.primary.opacity(opacity)))
        }
    }
}

struct RouteGeometry {
    enum PacketDirection: Equatable {
        case download
        case upload
    }

    struct Packet: Equatable {
        let direction: PacketDirection
        let point: CGPoint
        let radius: CGFloat
        let opacity: Double
    }
    struct Arc {
        let start: CGPoint
        let control: CGPoint
        let end: CGPoint
        let isDashed: Bool

        var path: Path {
            Path { path in
                path.move(to: start)
                path.addQuadCurve(to: end, control: control)
            }
        }

        func point(at t: Double) -> CGPoint {
            let u = 1 - t
            return CGPoint(
                x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
            )
        }
    }

    struct ProjectedRoute {
        let arc: Arc
        let share: Double
        let isStandby: Bool
    }

    struct Endpoint {
        enum Kind {
            case home
            case remote(isStandby: Bool)
        }

        let point: CGPoint
        let label: Text
        let kind: Kind
        let share: Double
        let priority: Int
    }

    let projectedRoutes: [ProjectedRoute]
    let endpoints: [Endpoint]

    init(
        plot: CGRect,
        frame: MapFrame,
        home: GeoCoordinate,
        routes: [HeroMapRoute],
        legibility: HeroLegibility
    ) {
        let homePoint = frame.point(home, plot: plot)
        var endpoints: [Endpoint] = [
            Endpoint(
                point: homePoint,
                label: Text("This Mac", bundle: .module),
                kind: .home,
                share: 1,
                priority: 1
            )
        ]
        var projected: [ProjectedRoute] = []

        for (index, route) in routes.enumerated() {
            let rawTarget = frame.point(route.coordinate, plot: plot)
            let endPoint = Self.separated(rawTarget, from: homePoint, within: plot)
            let priority = index == 0 ? 0 : 2 + index
            Self.mergeEndpoint(
                Endpoint(
                    point: endPoint,
                    label: Text(verbatim: route.place.displayName),
                    kind: .remote(isStandby: route.isStandby),
                    share: route.share,
                    priority: priority
                ),
                into: &endpoints
            )
            let ceiling = Self.arcCeiling(from: homePoint, to: endPoint, obstacles: legibility.textRects)
            let bulgeFactor: CGFloat = index == 0 ? 0.22 : 0.10
            let arc = Self.makeArc(
                from: homePoint,
                to: endPoint,
                ceiling: ceiling,
                bulgeFactor: bulgeFactor,
                isDashed: route.isStandby || route.place.isInferred
            )
            projected.append(ProjectedRoute(arc: arc, share: route.share, isStandby: route.isStandby))
        }

        self.projectedRoutes = projected
        self.endpoints = endpoints
    }

    func drawRoutes(_ context: inout GraphicsContext, legibility: HeroLegibility, isStopped: Bool) {
        guard !isStopped else { return }
        let downloadColor = Color(nsColor: Palette.download)
        for route in projectedRoutes.reversed() {
            let lineWidth: CGFloat = route.isStandby ? 1.25 : 1.05 + 1.05 * CGFloat(route.share)
            let baseOpacity = route.isStandby ? 0.42 : 0.40 + 0.50 * route.share
            let peak = route.arc.point(at: 0.5)
            let fade = legibility.factor(at: peak, minimumTop: 0.35, underTextScale: 0.35)
            let dash: [CGFloat] = route.isStandby ? [3, 4] : (route.arc.isDashed ? [4, 3] : [])
            context.stroke(
                route.arc.path,
                with: .color(downloadColor.opacity(baseOpacity * fade)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash)
            )
        }
    }

    func drawEndpoints(_ context: inout GraphicsContext, legibility: HeroLegibility, isStopped: Bool) {
        let downloadColor = Color(nsColor: Palette.download)
        for endpoint in endpoints {
            let point = endpoint.point
            let fade = legibility.factor(at: point, minimumTop: 0.35, underTextScale: 0.35)
            switch endpoint.kind {
            case .home:
                let radius: CGFloat = 3.2
                let halo = radius + 2.2
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - halo, y: point.y - halo, width: halo * 2, height: halo * 2)),
                    with: .color(Color.primary.opacity(0.14 * fade))
                )
                context.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                    with: .color(Color.primary.opacity(fade))
                )
            case .remote(let isStandby):
                guard !isStopped else { continue }
                let radius: CGFloat = 2.6 + 0.7 * CGFloat(endpoint.share)
                let strokeOpacity = (isStandby ? 0.55 : 0.85) * fade
                context.stroke(
                    Path(
                        ellipseIn: CGRect(
                            x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                    with: .color(downloadColor.opacity(strokeOpacity)),
                    style: StrokeStyle(lineWidth: 1.4)
                )
            }
        }
    }

    func packets(
        phase: Double,
        legibility: HeroLegibility,
        hasDownloadTraffic: Bool = true,
        hasUploadTraffic: Bool = true
    ) -> [Packet] {
        guard hasDownloadTraffic || hasUploadTraffic else { return [] }
        var result: [Packet] = []
        for (index, route) in projectedRoutes.enumerated() where !route.isStandby {
            let offset = Double(index) * 0.23
            let routePhase = (phase + offset).truncatingRemainder(dividingBy: 1)
            let scale = 0.7 + 0.3 * CGFloat(route.share)
            if hasDownloadTraffic {
                let point = route.arc.point(at: 1 - routePhase)
                let fade = legibility.factor(at: point)
                result.append(
                    Packet(
                        direction: .download,
                        point: point,
                        radius: 3.2 * scale,
                        opacity: (0.55 + 0.45 * route.share) * fade
                    )
                )
            }
            if hasUploadTraffic {
                let point = route.arc.point(at: (routePhase + 0.5).truncatingRemainder(dividingBy: 1))
                let fade = legibility.factor(at: point)
                result.append(
                    Packet(
                        direction: .upload,
                        point: point,
                        radius: 2.3 * scale,
                        opacity: (0.50 + 0.50 * route.share) * fade
                    )
                )
            }
        }
        return result
    }

    func drawPackets(
        _ context: inout GraphicsContext,
        phase: Double,
        legibility: HeroLegibility,
        hasDownloadTraffic: Bool = true,
        hasUploadTraffic: Bool = true
    ) {
        let downloadColor = Color(nsColor: Palette.download)
        let uploadColor = Color(nsColor: Palette.upload)
        for packet in packets(
            phase: phase,
            legibility: legibility,
            hasDownloadTraffic: hasDownloadTraffic,
            hasUploadTraffic: hasUploadTraffic
        ) {
            let color = packet.direction == .download ? downloadColor : uploadColor
            drawPacket(&context, point: packet.point, color: color, radius: packet.radius, opacity: packet.opacity)
        }
    }

    private func drawPacket(
        _ context: inout GraphicsContext,
        point: CGPoint,
        color: Color,
        radius: CGFloat,
        opacity: Double
    ) {
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: point.x - radius * 2, y: point.y - radius * 2, width: radius * 4, height: radius * 4)),
            with: .color(color.opacity(0.22 * opacity))
        )
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(color.opacity(opacity))
        )
    }

    func drawLabels(_ context: inout GraphicsContext, size: CGSize, legibility: HeroLegibility) {
        let bounds = CGRect(x: 6, y: 3, width: max(size.width - 12, 1), height: max(size.height - 6, 1))
        let dots = endpoints.map { CGRect(x: $0.point.x - 6, y: $0.point.y - 6, width: 12, height: 12) }
        let textObstacles = legibility.textRects.map { $0.insetBy(dx: -4, dy: -2) }
        let arcSamples = projectedRoutes.flatMap { route in
            stride(from: 0.0, through: 1.0, by: 0.05).map { route.arc.point(at: $0) }
        }
        var placed: [CGRect] = []
        let secondaryColor = Color(nsColor: Palette.heroSecondary)
        for endpoint in endpoints.sorted(by: { $0.priority < $1.priority }) {
            let resolved = context.resolve(
                endpoint.label
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(secondaryColor)
            )
            let textSize = resolved.measure(in: size)
            let point = endpoint.point
            let others = endpoints.filter { hypot($0.point.x - point.x, $0.point.y - point.y) > 1 }
            let away = others.reduce(CGVector.zero) { vector, other in
                let dx = point.x - other.point.x
                let dy = point.y - other.point.y
                let length = max(hypot(dx, dy), 0.001)
                return CGVector(dx: vector.dx + dx / length, dy: vector.dy + dy / length)
            }
            let candidates = Self.labelCandidates(around: point, textSize: textSize)
                .sorted {
                    $0.direction.dx * away.dx + $0.direction.dy * away.dy
                        > $1.direction.dx * away.dx + $1.direction.dy * away.dy
                }
            let fits: (CGRect) -> Bool = { rect in
                bounds.contains(rect)
                    && !dots.contains { $0.intersects(rect) }
                    && !textObstacles.contains { $0.intersects(rect) }
                    && !placed.contains { $0.insetBy(dx: -3, dy: -1).intersects(rect) }
                    && !arcSamples.contains { rect.insetBy(dx: -2, dy: -2).contains($0) }
            }
            let chosenRect: CGRect? =
                candidates.first(where: { fits($0.rect) })?.rect
                ?? candidates.lazy.map { Self.clamped($0.rect, within: bounds) }.first(where: fits)
            guard let chosenRect else { continue }
            placed.append(chosenRect)
            context.draw(resolved, in: chosenRect)
        }
    }

    private static func clamped(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        let maxX = max(bounds.minX, bounds.maxX - rect.width)
        let maxY = max(bounds.minY, bounds.maxY - rect.height)
        return CGRect(
            x: min(max(rect.minX, bounds.minX), maxX),
            y: min(max(rect.minY, bounds.minY), maxY),
            width: rect.width,
            height: rect.height
        )
    }

    private static func mergeEndpoint(_ candidate: Endpoint, into endpoints: inout [Endpoint]) {
        if let index = endpoints.firstIndex(where: {
            hypot($0.point.x - candidate.point.x, $0.point.y - candidate.point.y) < 5
        }) {
            if candidate.priority < endpoints[index].priority {
                endpoints[index] = candidate
            }
            return
        }
        endpoints.append(candidate)
    }

    private static func separated(
        _ point: CGPoint,
        from previous: CGPoint,
        within plot: CGRect,
        minimumHop: CGFloat = 20
    ) -> CGPoint {
        let dx = point.x - previous.x
        let dy = point.y - previous.y
        let length = hypot(dx, dy)
        guard length < minimumHop else { return point }
        let unit = length > 0.5 ? CGVector(dx: dx / length, dy: dy / length) : CGVector(dx: 1, dy: 0)
        let nudged = CGPoint(x: previous.x + unit.dx * minimumHop, y: previous.y + unit.dy * minimumHop)
        return CGPoint(
            x: min(max(nudged.x, plot.minX + 14), plot.maxX - 14),
            y: min(max(nudged.y, plot.minY + 6), plot.maxY - 6)
        )
    }

    private static func arcCeiling(from start: CGPoint, to end: CGPoint, obstacles: [CGRect]) -> CGFloat {
        let minX = min(start.x, end.x) - 6
        let maxX = max(start.x, end.x) + 6
        let lowestObstacle =
            obstacles
            .filter { $0.maxX >= minX && $0.minX <= maxX }
            .map(\.maxY)
            .max()
        return max((lowestObstacle ?? 2) + 6, 8)
    }

    private static func makeArc(
        from start: CGPoint,
        to end: CGPoint,
        ceiling: CGFloat,
        bulgeFactor: CGFloat,
        isDashed: Bool
    ) -> Arc {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let span = hypot(dx, dy)
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        guard span > 0.5 else { return Arc(start: start, control: mid, end: end, isDashed: isDashed) }
        var normal = CGVector(dx: -dy / span, dy: dx / span)
        if normal.dy > 0 { normal = CGVector(dx: -normal.dx, dy: -normal.dy) }
        var bulge = span * bulgeFactor
        if normal.dy < -0.01 {
            bulge = min(bulge, max((mid.y - ceiling) * 2 / -normal.dy, 0))
        }
        let control = CGPoint(x: mid.x + normal.dx * bulge, y: mid.y + normal.dy * bulge)
        return Arc(start: start, control: control, end: end, isDashed: isDashed)
    }

    private static func labelCandidates(
        around point: CGPoint,
        textSize: CGSize
    ) -> [(rect: CGRect, direction: CGVector)] {
        let gap: CGFloat = 7
        let w = textSize.width
        let h = textSize.height
        let diagonal = 0.7071
        return [
            (CGRect(x: point.x + gap, y: point.y - h / 2, width: w, height: h), CGVector(dx: 1, dy: 0)),
            (CGRect(x: point.x - gap - w, y: point.y - h / 2, width: w, height: h), CGVector(dx: -1, dy: 0)),
            (CGRect(x: point.x - w / 2, y: point.y + gap - 1, width: w, height: h), CGVector(dx: 0, dy: 1)),
            (CGRect(x: point.x - w / 2, y: point.y - gap + 1 - h, width: w, height: h), CGVector(dx: 0, dy: -1)),
            (CGRect(x: point.x + gap - 2, y: point.y + 2, width: w, height: h), CGVector(dx: diagonal, dy: diagonal)),
            (
                CGRect(x: point.x - gap + 2 - w, y: point.y + 2, width: w, height: h),
                CGVector(dx: -diagonal, dy: diagonal)
            ),
            (
                CGRect(x: point.x + gap - 2, y: point.y - 2 - h, width: w, height: h),
                CGVector(dx: diagonal, dy: -diagonal)
            ),
            (
                CGRect(x: point.x - gap + 2 - w, y: point.y - 2 - h, width: w, height: h),
                CGVector(dx: -diagonal, dy: -diagonal)
            ),
        ]
    }
}
