import SwiftUI

/// Modulates full-bleed chart strength so text over the hero stays legible without any
/// plate behind it.
struct HeroLegibility: Equatable {
    let treatment: HeroTextTreatment
    let textRects: [CGRect]
    /// Above this y the chart holds its faded floor (~29%); below `fullStrengthY` it is 100%.
    var fadedCeilingY: CGFloat = PanelMetrics.heroPlotTop - 8
    var fullStrengthY: CGFloat = PanelMetrics.heroPlotTop + 12
    /// Below this y full-bleed grids feather smoothly to 0 so the hero melts into the
    /// switches row with no hard horizontal cut.
    var bottomFadeStartY: CGFloat = PanelMetrics.heroHeight - 24
    var heroHeight: CGFloat = PanelMetrics.heroHeight

    /// Opacity multiplier at `point` for lit dots, map dots, arcs and moving packets.
    func factor(
        at point: CGPoint,
        minimumTop: Double = 0.29,
        underTextScale: Double = 0.16,
        fadesAtBottom: Bool = false
    ) -> Double {
        let vertical: Double
        if point.y >= fullStrengthY {
            vertical = 1
        } else if point.y <= fadedCeilingY {
            vertical = minimumTop
        } else {
            let t = Double((point.y - fadedCeilingY) / max(fullStrengthY - fadedCeilingY, 1))
            let smooth = t * t * (3 - 2 * t)
            vertical = minimumTop + (1 - minimumTop) * smooth
        }
        let bottom = fadesAtBottom ? bottomFeather(at: point.y) : 1
        let combined = vertical * bottom
        guard treatment == .dimUnderText else { return combined }
        return combined * textDim(at: point, floor: underTextScale)
    }

    /// Opacity multiplier at `point` for faint background texture (unlit LED dots): full
    /// in `.topFade`, dimmed beneath text in `.dimUnderText`.
    func textureFactor(at point: CGPoint) -> Double {
        guard treatment == .dimUnderText else { return 1 }
        return textDim(at: point, floor: 0.30)
    }

    /// Smoothly ramps from 1 at `bottomFadeStartY` down to 0 at `heroHeight`.
    func bottomFeather(at y: CGFloat) -> Double {
        guard y > bottomFadeStartY else { return 1 }
        guard y < heroHeight else { return 0 }
        let u = Double((heroHeight - y) / max(heroHeight - bottomFadeStartY, 1))
        return u * u * (3 - 2 * u)
    }

    private func textDim(at point: CGPoint, floor: Double, feather: CGFloat = 13) -> Double {
        var strongest = 1.0
        for rect in textRects {
            let padded = rect.insetBy(dx: -3, dy: -2)
            let dx = max(padded.minX - point.x, 0, point.x - padded.maxX)
            let dy = max(padded.minY - point.y, 0, point.y - padded.maxY)
            let distance = hypot(dx, dy)
            guard distance < feather else { continue }
            let u = Double(distance / feather)
            let smooth = u * u * (3 - 2 * u)
            strongest = min(strongest, floor + (1 - floor) * smooth)
        }
        return strongest
    }
}

/// The hero's live traffic in one of five styles, spanning the full `heroHeight`.
/// Download is always `PanelColor.download`, upload always `PanelColor.upload`; every
/// style uses `TrafficScale` so speeds read the same in each.
struct TrafficChart: View {
    let style: ChartStyle
    let samples: [TrafficSample]
    let home: GeoPoint?
    let routes: [MapRoute]
    let legibility: HeroLegibility
    /// The core is stopped: flat, dim, no motion.
    let isStopped: Bool
    var frameOverride: MapFrame?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch style {
            case .dotMatrix:
                Canvas { context, size in drawDotMatrix(&context, size, mirrored: true) }
            case .stackedDots:
                Canvas { context, size in drawDotMatrix(&context, size, mirrored: false) }
            case .curve:
                Canvas { context, size in drawLines(&context, size, stepped: false) }
            case .step:
                Canvas { context, size in drawLines(&context, size, stepped: true) }
            case .mirroredPulse:
                Canvas { context, size in drawMirroredPulse(&context, size) }
            case .flightArc:
                FlightArcMap(
                    home: home,
                    routes: routes,
                    legibility: legibility,
                    isStopped: isStopped,
                    isAnimated: !reduceMotion,
                    frameOverride: frameOverride
                )
            }
        }
        .opacity(isStopped ? 0.35 : 1)
        .frame(height: PanelMetrics.heroHeight)
        .accessibilityHidden(true)
    }

    private var plotted: [TrafficSample] {
        isStopped ? Array(repeating: .zero, count: TrafficSimulator.historyLength) : samples
    }

    // MARK: 点阵

    /// An LED matrix in the plot band, under the text, one column per second. Mirrored, it
    /// splits at the band's middle: upload lights up from there and download down. Stacked,
    /// download lights up from the bottom and upload on top of it. Each series reaches at
    /// most half the band, and its last dot lights by its fraction, so small changes show.
    /// Unlit dots are a faint texture that fades in from the band's top and bottom, and from
    /// where the history starts while it is shorter than the band, so the matrix never ends
    /// on a straight line.
    private func drawDotMatrix(_ context: inout GraphicsContext, _ size: CGSize, mirrored: Bool) {
        let pitch: CGFloat = 5
        let diameter: CGFloat = 3
        let columns = Int(size.width / pitch)
        let rows = Int((size.height - 4) / pitch)
        let originX = (size.width - CGFloat(columns) * pitch + pitch - diameter) / 2
        func y(ofRow row: Int) -> CGFloat { size.height - 2 - diameter - CGFloat(row) * pitch }

        // Rows from the bottom whose dots sit wholly in the plot band, as many for upload
        // as for download; an odd row out is left off at the top.
        let bandTop = PanelMetrics.heroPlotTop + 2
        let bandBottom = size.height - 4
        let bandRows = (0..<rows).filter { y(ofRow: $0) >= bandTop && y(ofRow: $0) + diameter <= bandBottom }
        let lowestRow = bandRows.first ?? 0
        let side = bandRows.count / 2
        let matrixRows = lowestRow..<(lowestRow + 2 * side)

        /// The texture's strength `steps` rows or columns in from an edge it fades in from.
        func fadeIn(_ steps: Int) -> Double {
            let t = min(Double(steps + 1) / 5, 1)
            return t * t * (3 - 2 * t)
        }

        let data = Array(plotted.suffix(columns))
        let firstColumn = columns - data.count
        for column in 0..<columns {
            let index = column - firstColumn
            guard index >= 0 else { continue }
            let sample = data[index]
            let up = TrafficScale.level(sample.upload) * Double(side)
            let down = TrafficScale.level(sample.download) * Double(side)
            // Each series' span of rows, counted from the band's bottom row.
            let half = Double(side)
            let spans: [(color: Color, from: Double, to: Double)] =
                mirrored
                ? [(PanelColor.download, half - down, half), (PanelColor.upload, half, half + up)]
                : [(PanelColor.download, 0, down), (PanelColor.upload, down, down + up)]
            let columnFade = firstColumn > 0 ? fadeIn(index) : 1
            for row in matrixRows {
                let rect = CGRect(
                    x: originX + CGFloat(column) * pitch, y: y(ofRow: row), width: diameter, height: diameter)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let path = Path(roundedRect: rect, cornerRadius: diameter * 0.32, style: .continuous)
                // How much of this dot each series covers.
                let position = Double(row - lowestRow)
                let lit = spans.map { span in
                    (color: span.color, strength: min(max(min(span.to, position + 1) - max(span.from, position), 0), 1))
                }
                if let full = lit.first(where: { $0.strength >= 1 }) {
                    context.fill(path, with: .color(full.color.opacity(legibility.factor(at: center))))
                    continue
                }
                let rowFade = fadeIn(min(row - matrixRows.lowerBound, matrixRows.upperBound - 1 - row))
                let texture = legibility.textureFactor(at: center) * rowFade * columnFade
                context.fill(path, with: .color(PanelColor.fill.opacity(texture)))
                for part in lit where part.strength > 0 {
                    let fade = legibility.factor(at: center) * part.strength
                    context.fill(path, with: .color(part.color.opacity(fade)))
                }
            }
        }
    }

    // MARK: 曲线 / 90° 阶梯

    /// Lines stay in the lower plot band so strokes never cross letters, while a soft
    /// taller area silhouette fades upward through the hero and feathers to clear at the
    /// bottom so there is no hard cut above the switches.
    private func drawLines(_ context: inout GraphicsContext, _ size: CGSize, stepped: Bool) {
        let baseline = size.height - 14
        let lineTop = PanelMetrics.heroPlotTop + 2
        if isStopped {
            let midY = (lineTop + baseline) / 2
            let line = Path { path in
                path.move(to: CGPoint(x: PanelMetrics.gutter, y: midY))
                path.addLine(to: CGPoint(x: size.width - PanelMetrics.gutter, y: midY))
            }
            context.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            return
        }
        let data = plotted
        guard data.count > 1 else { return }
        if data.allSatisfy({ $0.download == 0 && $0.upload == 0 }) {
            let line = Path { path in
                path.move(to: CGPoint(x: PanelMetrics.gutter, y: baseline))
                path.addLine(to: CGPoint(x: size.width - PanelMetrics.gutter, y: baseline))
            }
            context.stroke(line, with: .color(PanelColor.hairline), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            return
        }
        let lineHeight = max(baseline - lineTop, 1)
        let areaCeiling: CGFloat = 14
        let areaHeight = max(baseline - areaCeiling, 1)

        func points(height: CGFloat, _ value: (TrafficSample) -> Double) -> [CGPoint] {
            data.enumerated().map { index, sample in
                CGPoint(
                    x: size.width * CGFloat(index) / CGFloat(data.count - 1),
                    y: baseline - height * TrafficScale.level(value(sample))
                )
            }
        }

        let download = points(height: lineHeight, \.download)
        let upload = points(height: lineHeight, \.upload)
        let upperDownload = points(height: areaHeight, \.download)

        let downloadLine = stepped ? Self.steps(download) : Self.smooth(download)
        let uploadLine = stepped ? Self.steps(upload) : Self.smooth(upload)
        var tallArea = stepped ? Self.steps(upperDownload) : Self.smooth(upperDownload)
        tallArea.addLine(to: CGPoint(x: size.width, y: size.height))
        tallArea.addLine(to: CGPoint(x: 0, y: size.height))
        tallArea.closeSubpath()

        let peakOpacity = stepped ? 0.16 : 0.26
        let textOpacity = peakOpacity * 0.30
        let fullLoc = max(min(legibility.fullStrengthY / max(size.height, 1), 0.82), 0)
        let baseLoc = max(min(baseline / max(size.height, 1), 0.92), fullLoc + 0.02)
        context.drawLayer { layer in
            layer.fill(
                tallArea,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: PanelColor.download.opacity(textOpacity * 0.65), location: 0),
                        .init(
                            color: PanelColor.download.opacity(textOpacity),
                            location: max(min(legibility.fadedCeilingY / max(size.height, 1), fullLoc), 0)
                        ),
                        .init(color: PanelColor.download.opacity(peakOpacity), location: fullLoc),
                        .init(color: PanelColor.download.opacity(peakOpacity * 0.38), location: baseLoc),
                        .init(color: PanelColor.download.opacity(0), location: 0.985),
                        .init(color: PanelColor.download.opacity(0), location: 1),
                    ]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            if legibility.treatment == .dimUnderText, !legibility.textRects.isEmpty {
                var cutout = layer
                cutout.blendMode = .destinationOut
                cutout.drawLayer { mask in
                    mask.addFilter(.blur(radius: 8))
                    for rect in legibility.textRects {
                        let padded = rect.insetBy(dx: -4, dy: -2)
                        mask.fill(
                            Path(roundedRect: padded, cornerRadius: 6, style: .continuous),
                            with: .color(.black.opacity(0.75))
                        )
                    }
                }
            }
        }

        let join: CGLineJoin = stepped ? .miter : .round
        context.stroke(
            downloadLine,
            with: .color(PanelColor.download),
            style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: join)
        )
        context.stroke(
            uploadLine,
            with: .color(PanelColor.upload),
            style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: join)
        )
        if let lastDown = download.last, let lastUp = upload.last {
            for (point, color) in [(lastUp, PanelColor.upload), (lastDown, PanelColor.download)] {
                let dot = CGRect(x: point.x - 6, y: point.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
    }

    private static func steps(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: path.currentPoint?.y ?? point.y))
                path.addLine(to: point)
            }
        }
    }

    /// Catmull-Rom through every point, clamped so the curve never overshoots the plot.
    private static func smooth(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            let minY = points.map(\.y).min() ?? 0
            let maxY = points.map(\.y).max() ?? 0
            for index in 1..<points.count {
                let p0 = points[max(index - 2, 0)]
                let p1 = points[index - 1]
                let p2 = points[index]
                let p3 = points[min(index + 1, points.count - 1)]
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: min(max(p1.y + (p2.y - p0.y) / 6, minY), maxY))
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: min(max(p2.y - (p3.y - p1.y) / 6, minY), maxY))
                path.addCurve(to: p2, control1: c1, control2: c2)
            }
        }
    }

    // MARK: 镜像脉冲

    /// Stays a bottom band: its axis behind the text would be noise. Upload grows up from
    /// the axis and download down, as their arrows point.
    private func drawMirroredPulse(_ context: inout GraphicsContext, _ size: CGSize) {
        let pitch: CGFloat = 6
        let barWidth: CGFloat = 3
        let columns = Int(size.width / pitch)
        let data = Array(plotted.suffix(columns))
        let bandTop = PanelMetrics.heroPlotTop + 2
        let bandBottom = size.height - 4
        let midY = (bandTop + bandBottom) / 2
        let reach = max((bandBottom - bandTop) / 2 - 2, 4)
        context.fill(Path(CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)), with: .color(PanelColor.hairline))
        let originX = size.width - CGFloat(data.count) * pitch + (pitch - barWidth) / 2
        for (index, sample) in data.enumerated() {
            let x = originX + CGFloat(index) * pitch
            let down = max(reach * TrafficScale.level(sample.download), 1)
            let up = max(reach * TrafficScale.level(sample.upload), 1)
            let upBar = CGRect(x: x, y: midY - 1.5 - up, width: barWidth, height: up)
            let downBar = CGRect(x: x, y: midY + 1.5, width: barWidth, height: down)
            context.fill(
                Path(roundedRect: downBar, cornerRadius: barWidth / 2, style: .continuous),
                with: .color(PanelColor.download)
            )
            context.fill(
                Path(roundedRect: upBar, cornerRadius: barWidth / 2, style: .continuous),
                with: .color(PanelColor.upload)
            )
        }
    }
}
