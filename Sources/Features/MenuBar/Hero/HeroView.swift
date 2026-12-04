import AppKit
import SwiftUI

/// The top of the panel, edge to edge and fixed in height: the chart runs behind the text
/// with no plates, while the overlay reports only what is true for the current mode.
struct HeroView: View {
    let model: MenuBarModel
    let openSettings: () -> Void
    var mapFrameOverride: MapFrame?
    @State private var measuredRects: [ObstacleSlot: CGRect] = [:]

    nonisolated fileprivate static let coordinateSpace = "hero"

    enum ObstacleSlot: Hashable {
        case statusLeading
        case statusTrailing
        case title
        case subtitle
        case trailing
    }

    var body: some View {
        let headline = HeroHeadline.resolve(for: model)
        let legibility = HeroLegibility(
            treatment: model.heroTextTreatment,
            textRects: currentTextRects(for: headline)
        )
        ZStack(alignment: .topLeading) {
            TrafficChart(
                style: model.chartStyle,
                samples: model.samples,
                home: model.homePoint,
                routes: model.mapRoutes,
                legibility: legibility,
                isStopped: !model.isCoreRunning,
                frameOverride: mapFrameOverride
            )
            VStack(alignment: .leading, spacing: 0) {
                statusLine
                    .padding(.horizontal, PanelMetrics.gutter)
                    .padding(.top, 12)
                headlineRow(headline)
                    .padding(.horizontal, PanelMetrics.gutter)
                    .padding(.top, 4)
            }
        }
        .frame(height: PanelMetrics.heroHeight)
        .clipped()
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.isCoreRunning ? PanelColor.good : PanelColor.critical)
                    .frame(width: 7, height: 7)
                Group {
                    if model.isCoreRunning {
                        Text("Running", bundle: .module)
                    } else {
                        Text("Core stopped", bundle: .module)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(model.isCoreRunning ? PanelColor.heroSecondary : PanelColor.critical)
            }
            .trackObstacle(.statusLeading, in: $measuredRects)
            Spacer(minLength: 8)
            if model.isCoreRunning {
                Text("\(model.connectionCount) connections", bundle: .module)
                    .font(PanelFont.detail.monospacedDigit())
                    .foregroundStyle(PanelColor.heroSecondary)
                    .trackObstacle(.statusTrailing, in: $measuredRects)
            }
        }
    }

    private func headlineRow(_ headline: HeroHeadline) -> some View {
        HStack(alignment: .top, spacing: 12) {
            switch headline {
            case .stopped(let port):
                VStack(alignment: .leading, spacing: 3) {
                    Text("Port \(String(port)) is in use", bundle: .module)
                        .font(.system(size: 19, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .trackObstacle(.title, in: $measuredRects)
                    Text("Quit the other app or pick another port.", bundle: .module)
                        .font(PanelFont.detail)
                        .foregroundStyle(PanelColor.heroSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .trackObstacle(.subtitle, in: $measuredRects)
                }
                .layoutPriority(1)
            case .direct:
                EmptyView()
            case .idle(let hasStandby):
                VStack(alignment: .leading, spacing: 2) {
                    Text("No active traffic", bundle: .module)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(PanelColor.heroSecondary)
                        .lineLimit(1)
                        .trackObstacle(.title, in: $measuredRects)
                    if hasStandby {
                        Text("Standby route ready", bundle: .module)
                            .font(PanelFont.detail)
                            .foregroundStyle(PanelColor.heroSecondary)
                            .lineLimit(1)
                            .trackObstacle(.subtitle, in: $measuredRects)
                    }
                }
                .padding(.top, 2)
                .layoutPriority(1)
            case .exits(let title, let share, let subtitle):
                VStack(alignment: .leading, spacing: 2) {
                    HeroTitle(title: title, share: share)
                        .trackObstacle(.title, in: $measuredRects)
                    if !subtitle.isEmpty {
                        HeroSubtitleLine(parts: subtitle)
                            .trackObstacle(.subtitle, in: $measuredRects)
                    }
                }
                .layoutPriority(1)
            }
            Spacer(minLength: 0)
            if headline.isStopped {
                Button(action: openSettings) {
                    Text("Open Settings", bundle: .module)
                }
                .buttonStyle(PanelInlineButtonStyle(tint: PanelColor.critical, isProminent: true))
                .padding(.top, 10)
                .trackObstacle(.trailing, in: $measuredRects)
            } else {
                speeds(model.currentTraffic)
                    .padding(.top, 4)
                    .trackObstacle(.trailing, in: $measuredRects)
            }
        }
    }

    /// Upload over download, as the charts grow them, each led by its series' arrow so
    /// color is never the only cue.
    private func speeds(_ sample: TrafficSample) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            speed(sample.upload, systemImage: "arrow.up", color: PanelColor.upload)
            speed(sample.download, systemImage: "arrow.down", color: PanelColor.download)
        }
        .fixedSize()
    }

    /// The number and the unit each keep a fixed column, as wide as their widest text, so
    /// neither the number nor the arrow moves sideways as the speed changes.
    private func speed(_ value: Double, systemImage: String, color: Color) -> some View {
        let parts = TrafficScale.parts(value)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .padding(.trailing, Self.arrowSpacing)
            // Each text at its own width: a column exactly as wide as "000", rounded to the
            // pixel, would otherwise wrap "182" onto two lines.
            ZStack(alignment: .trailing) {
                Text(verbatim: Self.widestSpeedNumber).fixedSize().hidden()
                Text(verbatim: parts.number).fixedSize()
            }
            .font(PanelFont.heroSpeed)
            .padding(.trailing, Self.unitSpacing)
            ZStack(alignment: .leading) {
                ForEach(TrafficScale.units, id: \.self) { unit in
                    Text(verbatim: unit).fixedSize().hidden()
                }
                Text(verbatim: parts.unit).fixedSize()
            }
            .font(PanelFont.heroSpeedUnit)
            .foregroundStyle(PanelColor.heroSecondary)
        }
    }

    private static let arrowSpacing: CGFloat = 4
    private static let unitSpacing: CGFloat = 3
    /// Below 1000 in every unit, so at most three monospaced digits.
    private static let widestSpeedNumber = "000"

    /// Uses live SwiftUI geometry when present, falling back on pass 0 to CoreText
    /// measurements so single-pass off-screen renders already dim and avoid text blocks.
    func currentTextRects(for headline: HeroHeadline) -> [CGRect] {
        let estimated = Self.estimatedRects(for: headline, model: model)
        var slots: [ObstacleSlot] = [.statusLeading, .trailing]
        if model.isCoreRunning { slots.append(.statusTrailing) }
        if headline.hasTitle { slots.append(.title) }
        if headline.hasSubtitle { slots.append(.subtitle) }
        return slots.compactMap { slot in
            if let live = measuredRects[slot], live.width > 0, live.height > 0 { return live }
            return estimated[slot]
        }
    }

    static func estimatedRects(for headline: HeroHeadline, model: MenuBarModel) -> [ObstacleSlot: CGRect] {
        let width = PanelMetrics.width
        let gutter = PanelMetrics.gutter
        var rects: [ObstacleSlot: CGRect] = [:]

        let statusText =
            model.isCoreRunning
            ? String(localized: "Running", bundle: .module)
            : String(localized: "Core stopped", bundle: .module)
        let statusLeftW = 13 + textWidth(statusText, size: 12, weight: .medium)
        rects[.statusLeading] = CGRect(x: gutter, y: 12, width: statusLeftW, height: 15)

        if model.isCoreRunning {
            let connText = String(localized: "\(model.connectionCount) connections", bundle: .module)
            let connW = textWidth(connText, size: 12, weight: .regular)
            rects[.statusTrailing] = CGRect(x: width - gutter - connW, y: 12, width: connW, height: 15)
        }

        let trailingRect: CGRect
        if headline.isStopped {
            let btnText = String(localized: "Open Settings", bundle: .module)
            let btnW = textWidth(btnText, size: 12, weight: .medium) + 20
            trailingRect = CGRect(x: width - gutter - btnW, y: 41, width: btnW, height: 24)
        } else {
            let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            let unitW = TrafficScale.units.map { textWidth($0, size: 11, weight: .regular) }.max() ?? 0
            let speedW = 10 + arrowSpacing + textWidth(widestSpeedNumber, font: numberFont) + unitSpacing + unitW
            trailingRect = CGRect(x: width - gutter - speedW, y: 35, width: speedW, height: 35)
        }
        rects[.trailing] = trailingRect

        let maxLeftW = max(trailingRect.minX - 12 - gutter, 40)
        switch headline {
        case .stopped(let port):
            let title = String(localized: "Port \(String(port)) is in use", bundle: .module)
            let sub = String(localized: "Quit the other app or pick another port.", bundle: .module)
            rects[.title] = CGRect(
                x: gutter, y: 31, width: min(textWidth(title, size: 19, weight: .semibold), maxLeftW), height: 23)
            rects[.subtitle] = CGRect(
                x: gutter, y: 57, width: min(textWidth(sub, size: 12, weight: .regular), maxLeftW), height: 15)
        case .direct:
            break
        case .idle(let hasStandby):
            let title = String(localized: "No active traffic", bundle: .module)
            rects[.title] = CGRect(
                x: gutter, y: 33, width: min(textWidth(title, size: 17, weight: .medium), maxLeftW), height: 21)
            if hasStandby {
                let sub = String(localized: "Standby route ready", bundle: .module)
                rects[.subtitle] = CGRect(
                    x: gutter, y: 56, width: min(textWidth(sub, size: 12, weight: .regular), maxLeftW), height: 15)
            }
        case .exits(let title, let share, let subtitle):
            let line = share.map { "\(title) · \($0)" } ?? title
            rects[.title] = CGRect(
                x: gutter, y: 31, width: min(textWidth(line, size: 22, weight: .semibold), maxLeftW), height: 26)
            if !subtitle.isEmpty {
                let text = HeroSubtitlePart.joined(subtitle)
                rects[.subtitle] = CGRect(
                    x: gutter, y: 59, width: min(textWidth(text, size: 12, weight: .regular), maxLeftW), height: 15)
            }
        }
        return rects
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        textWidth(text, font: NSFont.systemFont(ofSize: size, weight: weight))
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

extension View {
    fileprivate func trackObstacle(
        _ slot: HeroView.ObstacleSlot,
        in rects: Binding<[HeroView.ObstacleSlot: CGRect]>
    ) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(HeroView.coordinateSpace))
        } action: { frame in
            rects.wrappedValue[slot] = frame
        }
        .onDisappear {
            rects.wrappedValue.removeValue(forKey: slot)
        }
    }
}

/// The hero's big line: an exit's name verbatim, with its share kept whole beside it. A
/// long line steps down in size, then the name truncates at its tail; the line keeps the
/// full size's height and baseline, so nothing below it moves.
private struct HeroTitle: View {
    let title: String
    let share: String?

    var body: some View {
        ZStack(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) {
            Text(verbatim: " ").font(PanelFont.heroTitle).hidden()
            ViewThatFits(in: .horizontal) {
                line(scale: 1, truncates: false)
                line(scale: 0.84, truncates: false)
                line(scale: 0.68, truncates: true)
            }
        }
    }

    private func line(scale: CGFloat, truncates: Bool) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: !truncates, vertical: false)
            if let share {
                Text(verbatim: " · \(share)").fixedSize()
            }
        }
        .font(.system(size: PanelFont.heroTitleSize * scale, weight: .semibold).monospacedDigit())
    }
}

/// One piece of the hero's second line. Pieces join with " · ".
enum HeroSubtitlePart: Equatable {
    /// Gives way at its tail when the line runs short: a route, a measurement.
    case text(String)
    /// An exit's name, which gives way at its tail, then its share, which never does.
    case exit(name: String, share: String)
    /// Always whole: "Direct 10%".
    case whole(String)

    static let separator = " · "

    /// The line as one string, for measuring.
    static func joined(_ parts: [Self]) -> String {
        parts.map { part in
            switch part {
            case .text(let text), .whole(let text): text
            case .exit(let name, let share): "\(name) \(share)"
            }
        }
        .joined(separator: separator)
    }
}

/// The hero's second line: when it runs short, each exit name truncates at its tail while
/// every share, and 直连's whole piece, stays in full.
struct HeroSubtitleLine: View {
    let parts: [HeroSubtitlePart]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(parts.indices, id: \.self) { index in
                if index > 0 {
                    Text(verbatim: HeroSubtitlePart.separator).fixedSize()
                }
                switch parts[index] {
                case .text(let text):
                    Text(verbatim: text).lineLimit(1).truncationMode(.tail)
                case .exit(let name, let share):
                    Text(verbatim: name).lineLimit(1).truncationMode(.tail)
                    Text(verbatim: " \(share)").fixedSize()
                case .whole(let text):
                    Text(verbatim: text).fixedSize()
                }
            }
        }
        .font(PanelFont.detail.monospacedDigit())
        .foregroundStyle(PanelColor.heroSecondary)
    }
}

/// What the hero's text area says in each mode and scenario, with zero duplication of the
/// mode picker or the selection rows below.
enum HeroHeadline: Equatable {
    case stopped(port: Int)
    case direct
    case idle(hasStandby: Bool)
    /// `share` is the top exit's share of the traffic, in 规则, kept whole beside its name.
    case exits(title: String, share: String? = nil, subtitle: [HeroSubtitlePart] = [])

    var isStopped: Bool {
        if case .stopped = self { return true }
        return false
    }

    var hasTitle: Bool {
        if case .direct = self { return false }
        return true
    }

    var hasSubtitle: Bool {
        switch self {
        case .stopped: true
        case .direct: false
        case .idle(let hasStandby): hasStandby
        case .exits(_, _, let subtitle): !subtitle.isEmpty
        }
    }

    static func resolve(for model: MenuBarModel) -> HeroHeadline {
        if let port = model.conflictingPort {
            return .stopped(port: port)
        }
        if model.mode == .direct {
            return .direct
        }
        if model.isIdle {
            return .idle(hasStandby: model.standbyExit != nil)
        }
        switch model.mode {
        case .direct:
            return .direct
        case .rule:
            return resolveRule(model: model)
        case .global:
            return resolveGlobal(model: model)
        }
    }

    private static func resolveRule(model: MenuBarModel) -> HeroHeadline {
        let exits = model.activeExits
        guard let top = exits.first else {
            return .idle(hasStandby: model.standbyExit != nil)
        }
        let topName = top.isDirect ? String(localized: "Direct", bundle: .module) : ProxyName.string(top.name)

        var parts: [HeroSubtitlePart] = []
        if !top.isDirect {
            if !top.via.isEmpty {
                let hopNames = top.via.map(ProxyName.string).joined(separator: " → ")
                parts.append(.text(String(localized: "via \(hopNames)", bundle: .module)))
            }
            if let badge = anomalyBadge(for: model.exitLocation(of: top.name)) {
                parts.append(.text(badge))
            }
        }
        for other in exits.dropFirst().prefix(2) {
            if other.isDirect {
                parts.append(.whole("\(String(localized: "Direct", bundle: .module)) \(percent(other.share))"))
            } else {
                parts.append(.exit(name: ProxyName.string(other.name), share: percent(other.share)))
            }
        }
        if parts.isEmpty, !top.isDirect, case .measured(let measured) = model.exitLocation(of: top.name) {
            parts.append(
                .text(String(localized: "\(measured.placeName) data center · \(measured.ip)", bundle: .module)))
        }
        return .exits(title: topName, share: percent(top.share), subtitle: parts)
    }

    /// Leads with the measured exit facts the checked proxy row below does not carry.
    private static func resolveGlobal(model: MenuBarModel) -> HeroHeadline {
        let exit = model.activeExits.first
        let proxyName =
            exit?.name
            ?? (model.globalSelection == model.chain.name ? model.chain.exitName : model.globalSelection)
        let via =
            exit?.via
            ?? (model.globalSelection == model.chain.name ? model.dialers[model.chain.exitName].map { [$0] } ?? [] : [])

        if proxyName == ExitTraffic.direct {
            return .direct
        }
        let viaNote = viaDescription(via, model: model)
        let location = model.exitLocation(of: proxyName)

        switch location {
        case .measured(let measured):
            let country = Places.countryName(measured.ipCountry)
            if measured.contradictsName {
                let title = String(localized: "Measured in \(country)", bundle: .module)
                let coloDetail =
                    measured.ipAndColoDiffer
                    ? String(localized: "\(country) IP · \(measured.placeName) data center", bundle: .module)
                    : String(localized: "\(measured.placeName) data center · \(measured.ip)", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, coloDetail]))
            }
            if measured.ipAndColoDiffer {
                let title = String(localized: "\(country) IP · \(measured.placeName) data center", bundle: .module)
                let detail = String(localized: "Websites see \(country) · \(measured.ip)", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, detail]))
            }
            if measured.hasSeveralExits {
                let title = String(localized: "\(measured.placeName) · Multiple exits", bundle: .module)
                let detail = String(localized: "Load-balanced · \(measured.ip)", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, detail]))
            }
            let title =
                measured.placeName == country
                ? String(localized: "\(measured.placeName) data center", bundle: .module)
                : "\(measured.placeName) · \(country)"
            let detail = String(localized: "Exit IP \(measured.ip)", bundle: .module)
            return .exits(title: title, subtitle: join([viaNote, detail]))

        case .approximate(let approximation):
            let guessedPlace: String? =
                if let airport = approximation.guess?.airport {
                    Places.placeName(ofAirport: airport)
                } else if let country = approximation.guess?.country {
                    Places.countryName(country)
                } else {
                    nil
                }
            let title =
                if let guessedPlace {
                    String(localized: "Near \(guessedPlace)", bundle: .module)
                } else {
                    String(localized: "Unverified exit", bundle: .module)
                }
            let reason =
                switch approximation.reason {
                case .failed:
                    String(localized: "Probe failed · Location estimated", bundle: .module)
                case .notProbed:
                    String(localized: "Not probed yet · Location estimated", bundle: .module)
                }
            return .exits(title: title, subtitle: join([viaNote, reason]))
        }
    }

    private static func anomalyBadge(for location: ExitLocation) -> String? {
        switch location {
        case .measured(let measured):
            let country = Places.countryName(measured.ipCountry)
            if measured.contradictsName {
                return String(localized: "Measured in \(country)", bundle: .module)
            }
            if measured.ipAndColoDiffer {
                return String(localized: "\(country) IP · \(measured.placeName) data center", bundle: .module)
            }
            if measured.hasSeveralExits {
                return String(localized: "Multiple exits", bundle: .module)
            }
            return nil
        case .approximate:
            return String(localized: "Approximate location", bundle: .module)
        }
    }

    private static func viaDescription(_ via: [String], model: MenuBarModel) -> String? {
        guard !via.isEmpty else { return nil }
        let places = via.map { hop -> String in
            switch model.exitLocation(of: hop) {
            case .measured(let measured):
                return measured.placeName
            case .approximate(let approximation):
                if let airport = approximation.guess?.airport { return Places.placeName(ofAirport: airport) }
                if let country = approximation.guess?.country { return Places.countryName(country) }
                return ProxyName.string(hop)
            }
        }
        let path = places.joined(separator: " → ")
        return String(localized: "via \(path)", bundle: .module)
    }

    private static func join(_ parts: [String?]) -> [HeroSubtitlePart] {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.map(HeroSubtitlePart.text)
    }

    private static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }
}

/// 规则 / 全局 / 直连.
enum ModeName {
    static func text(_ mode: OutboundMode) -> Text {
        switch mode {
        case .rule: Text("Rule", bundle: .module)
        case .global: Text("Global", bundle: .module)
        case .direct: Text("Direct", bundle: .module)
        }
    }
}
