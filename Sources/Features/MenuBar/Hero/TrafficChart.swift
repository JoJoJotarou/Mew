import DesignSystem
import Mihomo
import SwiftUI

enum HeroMetrics {
    static let plotTop: CGFloat = 84
    static let historyCapacity = CoreSession.defaultHistoryCapacity
}

/// Modulates full-bleed chart opacity so Hero text remains legible without background plates.
struct HeroLegibility: Equatable {
    let textRects: [CGRect]
    var fadedCeilingY: CGFloat = HeroMetrics.plotTop - 8
    var fullStrengthY: CGFloat = HeroMetrics.plotTop + 10
    var bottomFadeStartY: CGFloat = Metrics.heroHeight - 22
    var heroHeight: CGFloat = Metrics.heroHeight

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
        return vertical * bottom * textDim(at: point, floor: underTextScale)
    }

    func textureFactor(at point: CGPoint) -> Double {
        textDim(at: point, floor: 0.30)
    }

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

/// Five-style full-bleed Hero traffic visualization (`dotMatrix`, `curve`, `steps`, `pulse`, `flightArc`).
/// In all four plotted styles, upload grows UP from the center baseline in `Palette.upload`
/// and download grows DOWN from the center baseline in `Palette.download`.
struct TrafficChart: View {
    let style: HeroChartStyle
    let samples: [TrafficSample]
    let currentTraffic: TrafficSample
    let todayTotal: TrafficBytes
    let home: GeoCoordinate
    let routes: [HeroMapRoute]
    let legibility: HeroLegibility
    let isStopped: Bool
    let isStarting: Bool

    var body: some View {
        Group {
            switch style {
            case .dotMatrix:
                Canvas { context, size in drawDotMatrix(&context, size) }
            case .curve:
                Canvas { context, size in drawLines(&context, size, stepped: false) }
            case .steps:
                Canvas { context, size in drawLines(&context, size, stepped: true) }
            case .pulse:
                Canvas { context, size in drawMirroredPulse(&context, size) }
            case .flightArc:
                FlightArcMap(
                    home: home,
                    routes: routes,
                    legibility: legibility,
                    isStopped: isStopped || isStarting,
                    hasDownloadTraffic: currentTraffic.down > 0,
                    hasUploadTraffic: currentTraffic.up > 0
                )
            }
        }
        .opacity(isStopped ? 0.35 : 1)
        .frame(height: Metrics.heroHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Traffic Chart", bundle: .module))
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        if isStopped {
            return String(localized: "Core is stopped", bundle: .module)
        }
        if isStarting {
            return String(localized: "Core is starting", bundle: .module)
        }
        let formatter = ByteCountStyle(locale: ExitPlaceInference.defaultLocale)
        let up = formatter.formatSpeed(currentTraffic.up)
        let down = formatter.formatSpeed(currentTraffic.down)
        let total = formatter.format(Int64(todayTotal.total))
        return String(localized: "Upload \(up), download \(down), today \(total)", bundle: .module)
    }

    private var plotted: [TrafficSample] {
        (isStopped || isStarting) ? [] : samples
    }

    private static func plotBand(for size: CGSize) -> (top: CGFloat, bottom: CGFloat, midY: CGFloat, reach: CGFloat) {
        let top = HeroMetrics.plotTop + 2
        let bottom = max(size.height - 6, top + 8)
        let midY = (top + bottom) / 2
        let reach = max((bottom - top) / 2 - 2, 4)
        return (top, bottom, midY, reach)
    }

    private static func drawZeroBaseline(_ context: inout GraphicsContext, size: CGSize, midY: CGFloat, dashed: Bool) {
        let line = Path { path in
            path.move(to: CGPoint(x: Metrics.gutter, y: midY))
            path.addLine(to: CGPoint(x: size.width - Metrics.gutter, y: midY))
        }
        if dashed {
            context.stroke(
                line,
                with: .color(Color(nsColor: .separatorColor).opacity(0.75)),
                style: StrokeStyle(lineWidth: 1, dash: [3, 4])
            )
        } else {
            context.stroke(
                line,
                with: .color(Color(nsColor: .separatorColor).opacity(0.45)),
                style: StrokeStyle(lineWidth: 0.75)
            )
        }
    }

    // MARK: - Dot Matrix

    private func drawDotMatrix(_ context: inout GraphicsContext, _ size: CGSize) {
        let pitch: CGFloat = 5
        let diameter: CGFloat = 3
        let columns = Int(size.width / pitch)
        let rows = Int((size.height - 4) / pitch)
        guard columns > 0, rows > 0 else { return }
        let originX = (size.width - CGFloat(columns) * pitch + pitch - diameter) / 2
        func y(ofRow row: Int) -> CGFloat { size.height - 2 - diameter - CGFloat(row) * pitch }

        let bandTop = HeroMetrics.plotTop + 2
        let bandBottom = size.height - 4
        let bandRows = (0..<rows).filter { y(ofRow: $0) >= bandTop && y(ofRow: $0) + diameter <= bandBottom }
        guard !bandRows.isEmpty else { return }
        let lowestRow = bandRows[0]
        let side = bandRows.count / 2
        let split = lowestRow + side
        let matrixRows = lowestRow..<(split + side)

        func fadeIn(_ steps: Int) -> Double {
            let t = min(Double(steps + 1) / 5, 1)
            return t * t * (3 - 2 * t)
        }

        let unlitColor = Color(nsColor: .tertiarySystemFill)
        let uploadColor = Color(nsColor: Palette.upload)
        let downloadColor = Color(nsColor: Palette.download)

        let data = Array(plotted.suffix(columns))
        let firstColumn = columns - data.count

        if isStopped || isStarting {
            let midY = y(ofRow: split) + pitch / 2
            Self.drawZeroBaseline(&context, size: size, midY: midY, dashed: true)
        }

        for column in 0..<columns {
            let index = column - firstColumn
            let sample = index >= 0 ? data[index] : nil
            let up = sample.map { TrafficScale.level(Double($0.up)) * Double(side) } ?? 0
            let down = sample.map { TrafficScale.level(Double($0.down)) * Double(side) } ?? 0
            let columnFade = index >= 0 ? (firstColumn > 0 ? fadeIn(index) : 1) : 0.35

            for row in matrixRows {
                let rect = CGRect(
                    x: originX + CGFloat(column) * pitch,
                    y: y(ofRow: row),
                    width: diameter,
                    height: diameter
                )
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let path = Path(roundedRect: rect, cornerRadius: diameter * 0.32, style: .continuous)
                let lit: (color: Color, strength: Double)? =
                    if sample != nil, row >= split, row < split + side {
                        (uploadColor, min(max(up - Double(row - split), 0), 1))
                    } else if sample != nil, row < split, row >= split - side {
                        (downloadColor, min(max(down - Double(split - 1 - row), 0), 1))
                    } else {
                        nil
                    }

                if let lit, lit.strength >= 1 {
                    let fade = legibility.factor(at: center)
                    context.fill(path, with: .color(lit.color.opacity(fade)))
                    continue
                }

                let rowFade = fadeIn(min(row - matrixRows.lowerBound, matrixRows.upperBound - 1 - row))
                let texture = legibility.textureFactor(at: center) * rowFade * columnFade
                context.fill(path, with: .color(unlitColor.opacity(texture)))
                if let lit, lit.strength > 0 {
                    let fade = legibility.factor(at: center) * lit.strength
                    context.fill(path, with: .color(lit.color.opacity(fade)))
                }
            }
        }
    }

    // MARK: - Curve & 90° Steps (Upload UP, Download DOWN)

    private func drawLines(_ context: inout GraphicsContext, _ size: CGSize, stepped: Bool) {
        let band = Self.plotBand(for: size)
        if isStopped || isStarting {
            Self.drawZeroBaseline(&context, size: size, midY: band.midY, dashed: true)
            return
        }

        let data = Array(plotted.suffix(HeroMetrics.historyCapacity))
        let rightInset: CGFloat = 5
        let usableWidth = max(size.width - rightInset, 1)
        let uploadColor = Color(nsColor: Palette.upload)
        let downloadColor = Color(nsColor: Palette.download)

        guard !data.isEmpty, !data.allSatisfy({ $0.up == 0 && $0.down == 0 }) else {
            Self.drawIdleLines(
                &context,
                size: size,
                midY: band.midY,
                uploadColor: uploadColor,
                downloadColor: downloadColor
            )
            return
        }

        Self.drawZeroBaseline(&context, size: size, midY: band.midY, dashed: false)

        let capacity = HeroMetrics.historyCapacity
        let startSlot = capacity - data.count
        var uploadPoints: [CGPoint] = data.enumerated().map { index, sample in
            let x = usableWidth * CGFloat(startSlot + index) / CGFloat(capacity - 1)
            let y = band.midY - band.reach * TrafficScale.level(Double(sample.up))
            return CGPoint(x: x, y: y)
        }
        var downloadPoints: [CGPoint] = data.enumerated().map { index, sample in
            let x = usableWidth * CGFloat(startSlot + index) / CGFloat(capacity - 1)
            let y = band.midY + band.reach * TrafficScale.level(Double(sample.down))
            return CGPoint(x: x, y: y)
        }
        if uploadPoints.count == 1, let singleUp = uploadPoints.first, let singleDown = downloadPoints.first {
            let step = usableWidth / CGFloat(max(capacity - 1, 1))
            uploadPoints = [CGPoint(x: max(singleUp.x - step, 0), y: singleUp.y), singleUp]
            downloadPoints = [CGPoint(x: max(singleDown.x - step, 0), y: singleDown.y), singleDown]
        }

        let uploadPath = stepped ? Self.steps(uploadPoints) : Self.smooth(uploadPoints)
        let downloadPath = stepped ? Self.steps(downloadPoints) : Self.smooth(downloadPoints)

        let fillOpacity = stepped ? 0.16 : 0.22

        context.drawLayer { layer in
            if let firstUp = uploadPoints.first, let lastUp = uploadPoints.last {
                var upArea = uploadPath
                upArea.addLine(to: CGPoint(x: lastUp.x, y: band.midY))
                upArea.addLine(to: CGPoint(x: firstUp.x, y: band.midY))
                upArea.closeSubpath()
                layer.fill(
                    upArea,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: uploadColor.opacity(fillOpacity), location: 0),
                            .init(color: uploadColor.opacity(fillOpacity * 0.2), location: 1),
                        ]),
                        startPoint: CGPoint(x: 0, y: band.top),
                        endPoint: CGPoint(x: 0, y: band.midY)
                    )
                )
            }

            if let firstDown = downloadPoints.first, let lastDown = downloadPoints.last {
                var downArea = downloadPath
                downArea.addLine(to: CGPoint(x: lastDown.x, y: band.midY))
                downArea.addLine(to: CGPoint(x: firstDown.x, y: band.midY))
                downArea.closeSubpath()
                layer.fill(
                    downArea,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: downloadColor.opacity(fillOpacity * 0.2), location: 0),
                            .init(color: downloadColor.opacity(fillOpacity), location: 1),
                        ]),
                        startPoint: CGPoint(x: 0, y: band.midY),
                        endPoint: CGPoint(x: 0, y: band.bottom)
                    )
                )
            }

            let join: CGLineJoin = stepped ? .miter : .round
            layer.stroke(
                uploadPath,
                with: .color(uploadColor),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: join)
            )
            layer.stroke(
                downloadPath,
                with: .color(downloadColor),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: join)
            )

            if let lastUp = uploadPoints.last, let lastDown = downloadPoints.last {
                for (point, color) in [(lastUp, uploadColor), (lastDown, downloadColor)] {
                    let dot = CGRect(x: point.x - 2.25, y: point.y - 2.25, width: 4.5, height: 4.5)
                    layer.fill(Path(ellipseIn: dot), with: .color(color))
                }
            }

            applyPlotLegibility(&layer, size: size)
        }
    }

    private static func drawIdleLines(
        _ context: inout GraphicsContext,
        size: CGSize,
        midY: CGFloat,
        uploadColor: Color,
        downloadColor: Color
    ) {
        Self.drawZeroBaseline(&context, size: size, midY: midY, dashed: false)

        let startX = Metrics.gutter
        let endX = max(size.width - Metrics.gutter, startX + 1)
        let upY = midY - 1.25
        let downY = midY + 1.25

        let upPath = Path { path in
            path.move(to: CGPoint(x: startX, y: upY))
            path.addLine(to: CGPoint(x: endX, y: upY))
        }
        let downPath = Path { path in
            path.move(to: CGPoint(x: startX, y: downY))
            path.addLine(to: CGPoint(x: endX, y: downY))
        }

        context.stroke(
            upPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: uploadColor.opacity(0.06), location: 0),
                    .init(color: uploadColor.opacity(0.36), location: 1),
                ]),
                startPoint: CGPoint(x: startX, y: upY),
                endPoint: CGPoint(x: endX, y: upY)
            ),
            style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
        )
        context.stroke(
            downPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: downloadColor.opacity(0.06), location: 0),
                    .init(color: downloadColor.opacity(0.36), location: 1),
                ]),
                startPoint: CGPoint(x: startX, y: downY),
                endPoint: CGPoint(x: endX, y: downY)
            ),
            style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
        )

        let dotRadius: CGFloat = 2.0
        for (y, color) in [(upY, uploadColor), (downY, downloadColor)] {
            let dot = CGRect(x: endX - dotRadius, y: y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
            context.fill(Path(ellipseIn: dot), with: .color(color.opacity(0.72)))
        }
    }

    private func applyPlotLegibility(_ layer: inout GraphicsContext, size: CGSize) {
        let topFadeStart = max(min(legibility.fadedCeilingY / max(size.height, 1), 0.72), 0.05)
        let topFadeEnd = max(min(legibility.fullStrengthY / max(size.height, 1), 0.78), topFadeStart + 0.02)
        layer.blendMode = .destinationIn
        layer.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.29), location: 0),
                    .init(color: .black.opacity(0.29), location: topFadeStart),
                    .init(color: .black.opacity(1), location: topFadeEnd),
                    .init(color: .black.opacity(1), location: 1),
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
        // Softly dim any curve/step segment that enters a measured text bounding box.
        layer.blendMode = .destinationOut
        for rect in legibility.textRects {
            let expanded = rect.insetBy(dx: -6, dy: -4)
            layer.fill(
                Path(roundedRect: expanded, cornerRadius: 6, style: .continuous),
                with: .color(.black.opacity(0.72))
            )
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

    /// Clamped Catmull-Rom spline that smoothly interpolates every point without overshoot.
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

    // MARK: - Mirrored Pulse (Upload UP, Download DOWN)

    private func drawMirroredPulse(_ context: inout GraphicsContext, _ size: CGSize) {
        let pitch: CGFloat = 6
        let barWidth: CGFloat = 3
        let columns = Int(size.width / pitch)
        let band = Self.plotBand(for: size)

        if isStopped || isStarting {
            Self.drawZeroBaseline(&context, size: size, midY: band.midY, dashed: true)
            return
        }

        let data = Array(plotted.suffix(columns))
        let uploadColor = Color(nsColor: Palette.upload)
        let downloadColor = Color(nsColor: Palette.download)

        guard !data.isEmpty, !data.allSatisfy({ $0.up == 0 && $0.down == 0 }) else {
            Self.drawZeroBaseline(&context, size: size, midY: band.midY, dashed: false)
            guard columns > 0 else { return }
            let insetColumns = max(Int(ceil(Metrics.gutter / pitch)), 0)
            let firstColumn = min(insetColumns, max(columns - 1, 0))
            let lastColumn = max(columns - 1 - insetColumns, firstColumn)
            let span = max(lastColumn - firstColumn, 1)
            let originX = (size.width - CGFloat(columns) * pitch + pitch - barWidth) / 2
            let tickHeight: CGFloat = 1.75
            for column in firstColumn...lastColumn {
                let x = originX + CGFloat(column) * pitch
                let t = Double(column - firstColumn) / Double(span)
                let opacity = 0.14 + 0.24 * t
                let upTick = CGRect(x: x, y: band.midY - 1.5 - tickHeight, width: barWidth, height: tickHeight)
                let downTick = CGRect(x: x, y: band.midY + 1.5, width: barWidth, height: tickHeight)
                context.fill(
                    Path(roundedRect: upTick, cornerRadius: tickHeight / 2, style: .continuous),
                    with: .color(uploadColor.opacity(opacity))
                )
                context.fill(
                    Path(roundedRect: downTick, cornerRadius: tickHeight / 2, style: .continuous),
                    with: .color(downloadColor.opacity(opacity))
                )
            }
            return
        }

        Self.drawZeroBaseline(&context, size: size, midY: band.midY, dashed: false)

        let originX = size.width - CGFloat(data.count) * pitch + (pitch - barWidth) / 2
        for (index, sample) in data.enumerated() {
            let x = originX + CGFloat(index) * pitch
            let up = max(band.reach * TrafficScale.level(Double(sample.up)), 1.5)
            let down = max(band.reach * TrafficScale.level(Double(sample.down)), 1.5)
            let upBar = CGRect(x: x, y: band.midY - 1.5 - up, width: barWidth, height: up)
            let downBar = CGRect(x: x, y: band.midY + 1.5, width: barWidth, height: down)
            let upFade = legibility.factor(at: CGPoint(x: upBar.midX, y: upBar.minY))
            let downFade = legibility.factor(at: CGPoint(x: downBar.midX, y: downBar.maxY))
            context.fill(
                Path(roundedRect: upBar, cornerRadius: barWidth / 2, style: .continuous),
                with: .color(uploadColor.opacity(upFade))
            )
            context.fill(
                Path(roundedRect: downBar, cornerRadius: barWidth / 2, style: .continuous),
                with: .color(downloadColor.opacity(downFade))
            )
        }
    }
}
