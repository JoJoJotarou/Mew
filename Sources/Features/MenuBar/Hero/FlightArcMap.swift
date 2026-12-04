import SwiftUI

/// One stop along a route on the flight-arc map, resolved to a coordinate and a
/// localized place name.
struct MapHop: Hashable, Sendable {
    let point: GeoPoint
    let label: String
    let isApproximate: Bool
}

/// One route from 本机 to an exit (through any relay hops in front of it).
struct MapRoute: Hashable, Sendable {
    enum Style: Hashable, Sendable {
        case measured
        /// IP country ≠ colo country, or measurement ≠ node name.
        case mismatch
        /// Probes reached more than one server or data centre.
        case severalExits
        /// Probes failed or have not run yet; drawn from `Places.guess`.
        case approximate
        /// Idle standby route from the main group or global pick.
        case standby
    }

    let hops: [MapHop]
    /// Share of active traffic, 0...1.
    let share: Double
    let style: Style

    var carriesTraffic: Bool { style != .standby }
}

/// Precomputed land/sea classification for every dot of one `MapFrame`, so the 30fps
/// packet animation never queries `WorldMap.isLand` or projects coordinates.
struct MapDotGrid: Equatable {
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

/// 航线弧: a full-bleed dot-grid world map from Natural Earth (`WorldMap.isLand`),
/// framed on 本机 and every active exit or chain hop, panning and zooming over 0.6s when
/// the exits change.
struct FlightArcMap: View {
    let home: GeoPoint?
    let routes: [MapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool
    let isAnimated: Bool
    var frameOverride: MapFrame?

    static let panZoomDuration = 0.6
    static let plotPadding = CGSize(width: 44, height: 10)
    static let bottomFeatherInset: CGFloat = 10

    static func plotRect(in size: CGSize) -> CGRect {
        let top = PanelMetrics.heroPlotTop - 2
        let bottom = max(size.height - bottomFeatherInset, top + 1)
        return CGRect(x: 0, y: top, width: size.width, height: bottom - top)
    }

    static func targetFrame(home: GeoPoint?, routes: [MapRoute], in size: CGSize) -> MapFrame {
        let points = ([home].compactMap { $0 }) + routes.flatMap { $0.hops.map(\.point) }
        return MapFrame.fitting(points, in: plotRect(in: size), padding: plotPadding)
    }

    var body: some View {
        GeometryReader { proxy in
            let target = frameOverride ?? Self.targetFrame(home: home, routes: routes, in: proxy.size)
            AnimatedFlightMap(
                frame: target,
                home: home,
                routes: routes,
                legibility: legibility,
                isStopped: isStopped,
                isAnimated: isAnimated
            )
            .animation(
                isAnimated && frameOverride == nil ? .smooth(duration: Self.panZoomDuration) : nil, value: target)
        }
    }
}

/// Animates `MapFrame` smoothly while keeping the precomputed dot-and-arc canvas separate
/// from the 30fps packet timeline.
private struct AnimatedFlightMap: View, Animatable {
    var frame: MapFrame
    let home: GeoPoint?
    let routes: [MapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool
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
            if !isStopped, home != nil, routes.contains(where: \.carriesTraffic) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isAnimated)) { timeline in
                    let phase =
                        isAnimated
                        ? timeline.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: Self.packetPeriod) / Self.packetPeriod
                        : 0.5
                    Canvas { context, size in
                        FlightMapGeometry(size: size, frame: frame, home: home, routes: routes, legibility: legibility)
                            .drawPackets(&context, phase: phase, legibility: legibility)
                    }
                }
            }
        }
    }
}

/// Draws the precomputed land grid, route arcs, endpoint markers and labels. Does not
/// depend on `TimelineView`, so steady packet motion never redraws it.
private struct StaticFlightMapLayer: View, Equatable {
    let frame: MapFrame
    let home: GeoPoint?
    let routes: [MapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool

    var body: some View {
        Canvas { context, size in
            let plot = FlightArcMap.plotRect(in: size)
            let grid = MapDotGrid(size: size, plot: plot, frame: frame)
            Self.drawDots(&context, grid: grid, legibility: legibility)
            let geometry = FlightMapGeometry(
                size: size, frame: frame, home: home, routes: routes, legibility: legibility)
            geometry.drawRoutes(&context, legibility: legibility, isStopped: isStopped)
            geometry.drawEndpoints(&context, legibility: legibility)
            geometry.drawLabels(&context, size: size, legibility: legibility)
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

/// Screen-space arcs and deduplicated endpoints for one `MapFrame`.
private struct FlightMapGeometry {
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
        let arcs: [Arc]
        let share: Double
        let style: MapRoute.Style
    }

    struct Endpoint {
        enum Kind {
            case home
            case remote(MapRoute.Style)
        }

        let point: CGPoint
        let label: Text
        let kind: Kind
        let share: Double
        let priority: Int
    }

    let projectedRoutes: [ProjectedRoute]
    let endpoints: [Endpoint]

    init(size: CGSize, frame: MapFrame, home: GeoPoint?, routes: [MapRoute], legibility: HeroLegibility) {
        let plot = FlightArcMap.plotRect(in: size)
        var endpoints: [Endpoint] = []
        var projected: [ProjectedRoute] = []

        let homeScreen = home.map { frame.point($0, plot: plot) }
        if let homeScreen {
            endpoints.append(
                Endpoint(
                    point: homeScreen,
                    label: Text("This Mac", bundle: .module),
                    kind: .home,
                    share: 1,
                    priority: 1
                )
            )
        }

        for (routeIndex, route) in routes.enumerated() {
            var chainPoints: [CGPoint] = homeScreen.map { [$0] } ?? []
            for (hopIndex, hop) in route.hops.enumerated() {
                var point = frame.point(hop.point, plot: plot)
                if let previous = chainPoints.last {
                    point = Self.separated(point, from: previous, within: plot)
                }
                chainPoints.append(point)
                let isExit = hopIndex == route.hops.count - 1
                let hopStyle: MapRoute.Style =
                    if isExit {
                        route.style
                    } else {
                        hop.isApproximate ? .approximate : .measured
                    }
                let priority = isExit && routeIndex == 0 ? 0 : 2 + routeIndex * 4 + hopIndex
                Self.mergeEndpoint(
                    Endpoint(
                        point: point,
                        label: Text(verbatim: hop.label),
                        kind: .remote(hopStyle),
                        share: route.share,
                        priority: priority
                    ),
                    into: &endpoints
                )
            }

            guard chainPoints.count > 1 else { continue }
            var arcs: [Arc] = []
            let bulgeFactor: CGFloat = routeIndex == 0 ? 0.22 : 0.10
            for legIndex in 0..<(chainPoints.count - 1) {
                let start = chainPoints[legIndex]
                let end = chainPoints[legIndex + 1]
                let hop = route.hops[min(legIndex, route.hops.count - 1)]
                let isDashed = route.style == .standby || route.style == .approximate || hop.isApproximate
                let ceiling = Self.arcCeiling(from: start, to: end, obstacles: legibility.textRects)
                arcs.append(
                    Self.makeArc(
                        from: start, to: end, ceiling: ceiling, bulgeFactor: bulgeFactor, isDashed: isDashed))
            }
            projected.append(ProjectedRoute(arcs: arcs, share: route.share, style: route.style))
        }

        projectedRoutes = projected
        self.endpoints = endpoints
    }

    func drawRoutes(_ context: inout GraphicsContext, legibility: HeroLegibility, isStopped: Bool) {
        guard !isStopped else { return }
        // Draw smaller shares first so the dominant route sits cleanly on top.
        for route in projectedRoutes.reversed() {
            let lineWidth: CGFloat =
                route.style == .standby ? 1.25 : 1.05 + 1.05 * CGFloat(route.share)
            let baseOpacity =
                route.style == .standby ? 0.42 : 0.40 + 0.50 * route.share
            for arc in route.arcs {
                let peak = arc.point(at: 0.5)
                let fade = legibility.factor(at: peak, minimumTop: 0.35, underTextScale: 0.35)
                let dash: [CGFloat] =
                    if route.style == .standby {
                        [3, 4]
                    } else if arc.isDashed {
                        [4, 3]
                    } else {
                        []
                    }
                context.stroke(
                    arc.path,
                    with: .color(PanelColor.download.opacity(baseOpacity * fade)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: dash)
                )
            }
        }
    }

    func drawEndpoints(_ context: inout GraphicsContext, legibility: HeroLegibility) {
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
            case .remote(let style):
                let radius: CGFloat = 2.6 + 0.7 * CGFloat(endpoint.share)
                switch style {
                case .approximate, .standby:
                    let strokeOpacity = (style == .standby ? 0.55 : 0.85) * fade
                    context.stroke(
                        Path(
                            ellipseIn: CGRect(
                                x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                        with: .color(PanelColor.download.opacity(strokeOpacity)),
                        style: StrokeStyle(lineWidth: 1.4)
                    )
                case .mismatch:
                    let ring = radius + 2.6
                    context.stroke(
                        Path(
                            ellipseIn: CGRect(x: point.x - ring, y: point.y - ring, width: ring * 2, height: ring * 2)),
                        with: .color(PanelColor.fair.opacity(0.9 * fade)),
                        style: StrokeStyle(lineWidth: 1.25)
                    )
                    fillRemoteCenter(&context, point: point, radius: radius, fade: fade)
                case .severalExits:
                    let ring = radius + 2.6
                    context.stroke(
                        Path(
                            ellipseIn: CGRect(x: point.x - ring, y: point.y - ring, width: ring * 2, height: ring * 2)),
                        with: .color(PanelColor.download.opacity(0.65 * fade)),
                        style: StrokeStyle(lineWidth: 1.1)
                    )
                    fillRemoteCenter(&context, point: point, radius: radius, fade: fade)
                case .measured:
                    let halo = radius + 2.2
                    context.fill(
                        Path(
                            ellipseIn: CGRect(x: point.x - halo, y: point.y - halo, width: halo * 2, height: halo * 2)),
                        with: .color(PanelColor.download.opacity((0.12 + 0.10 * endpoint.share) * fade))
                    )
                    fillRemoteCenter(&context, point: point, radius: radius, fade: fade)
                }
            }
        }
    }

    private func fillRemoteCenter(
        _ context: inout GraphicsContext, point: CGPoint, radius: CGFloat, fade: Double
    ) {
        context.fill(
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
            with: .color(PanelColor.download.opacity(fade))
        )
    }

    func drawPackets(_ context: inout GraphicsContext, phase: Double, legibility: HeroLegibility) {
        for (index, route) in projectedRoutes.enumerated() where route.style != .standby {
            let offset = Double(index) * 0.23
            let routePhase = (phase + offset).truncatingRemainder(dividingBy: 1)
            let scale = 0.7 + 0.3 * CGFloat(route.share)
            drawPacket(
                &context,
                arcs: route.arcs,
                progress: 1 - routePhase,
                color: PanelColor.download,
                radius: 3.2 * scale,
                opacity: 0.55 + 0.45 * route.share,
                legibility: legibility
            )
            drawPacket(
                &context,
                arcs: route.arcs,
                progress: (routePhase + 0.5).truncatingRemainder(dividingBy: 1),
                color: PanelColor.upload,
                radius: 2.3 * scale,
                opacity: 0.50 + 0.50 * route.share,
                legibility: legibility
            )
        }
    }

    private func drawPacket(
        _ context: inout GraphicsContext,
        arcs: [Arc],
        progress: Double,
        color: Color,
        radius: CGFloat,
        opacity: Double,
        legibility: HeroLegibility
    ) {
        let lengths = arcs.map { hypot($0.end.x - $0.start.x, $0.end.y - $0.start.y) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return }
        var remaining = progress * total
        for (arc, length) in zip(arcs, lengths) {
            if remaining <= length {
                let point = arc.point(at: remaining / max(length, 0.001))
                let fade = legibility.factor(at: point)
                let finalOpacity = opacity * fade
                context.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: point.x - radius * 2, y: point.y - radius * 2, width: radius * 4, height: radius * 4)),
                    with: .color(color.opacity(0.22 * finalOpacity))
                )
                context.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                    with: .color(color.opacity(finalOpacity))
                )
                return
            }
            remaining -= length
        }
    }

    func drawLabels(_ context: inout GraphicsContext, size: CGSize, legibility: HeroLegibility) {
        let bounds = CGRect(x: 6, y: 3, width: max(size.width - 12, 1), height: max(size.height - 12, 1))
        let dots = endpoints.map { CGRect(x: $0.point.x - 6, y: $0.point.y - 6, width: 12, height: 12) }
        let textObstacles = legibility.textRects.map { $0.insetBy(dx: -4, dy: -2) }
        let arcSamples = projectedRoutes.flatMap { route in
            route.arcs.flatMap { arc in stride(from: 0.0, through: 1, by: 0.05).map { arc.point(at: $0) } }
        }
        var placed: [CGRect] = []
        let ordered = endpoints.sorted { $0.priority < $1.priority }
        for endpoint in ordered {
            let resolved = context.resolve(
                endpoint.label.font(.system(size: 9.5, weight: .medium)).foregroundStyle(PanelColor.heroSecondary)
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
            let free = candidates.first { candidate in
                let rect = candidate.rect
                return bounds.contains(rect)
                    && !dots.contains { $0.intersects(rect) }
                    && !textObstacles.contains { $0.intersects(rect) }
                    && !placed.contains { $0.insetBy(dx: -3, dy: -1).intersects(rect) }
                    && !arcSamples.contains { rect.insetBy(dx: -2, dy: -2).contains($0) }
            }
            guard let free else { continue }
            placed.append(free.rect)
            context.draw(resolved, in: free.rect)
        }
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

    /// Keeps adjacent stops at least `minimumHop` apart so coincident or nearby cities on a
    /// trans-oceanic frame still draw a readable hop without moving 本机.
    private static func separated(
        _ point: CGPoint, from previous: CGPoint, within plot: CGRect, minimumHop: CGFloat = 20
    )
        -> CGPoint
    {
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

    /// Keeps an upward-bowing arc clear of any text block that overlaps its horizontal span.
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
        from start: CGPoint, to end: CGPoint, ceiling: CGFloat, bulgeFactor: CGFloat, isDashed: Bool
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
