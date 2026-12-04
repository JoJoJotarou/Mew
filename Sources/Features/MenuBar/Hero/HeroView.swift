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
                    Text("Quit the app using the port, or change it in Settings.", bundle: .module)
                        .font(PanelFont.detail)
                        .foregroundStyle(PanelColor.heroSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .trackObstacle(.subtitle, in: $measuredRects)
                }
                .layoutPriority(1)
            case .direct:
                EmptyView()
            case .exits(let title, let share, let subtitle, let nodes):
                VStack(alignment: .leading, spacing: 2) {
                    HeroTitle(title: title, share: share)
                        .trackObstacle(.title, in: $measuredRects)
                    if !subtitle.isEmpty {
                        HeroSubtitleLine(parts: subtitle)
                            .trackObstacle(.subtitle, in: $measuredRects)
                    }
                }
                .help(Text(verbatim: nodes ?? ""))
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
            let sub = String(localized: "Quit the app using the port, or change it in Settings.", bundle: .module)
            rects[.title] = CGRect(
                x: gutter, y: 31, width: min(textWidth(title, size: 19, weight: .semibold), maxLeftW), height: 23)
            rects[.subtitle] = CGRect(
                x: gutter, y: 57, width: min(textWidth(sub, size: 12, weight: .regular), maxLeftW), height: 15)
        case .direct:
            break
        case .exits(let title, let share, let subtitle, _):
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

/// The hero's big line: an exit's place verbatim, with its share kept whole beside it. A
/// long line steps down in size, then the place truncates at its tail; the line keeps the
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
    /// An exit's place, which gives way at its tail, then its share, which never does.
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

/// The hero's second line: when it runs short, each exit place truncates at its tail while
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
    /// `share` is the top exit's share of the traffic, in 规则, kept whole beside its place.
    /// While idle there is no share: the title is the exit standing ready, and the speeds'
    /// 0 B/s says it is idle. `nodes`, the tooltip, keeps the raw node names the title and
    /// subtitle replace with places.
    case exits(title: String, share: String? = nil, subtitle: [HeroSubtitlePart] = [], nodes: String? = nil)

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
        case .exits(_, _, let subtitle, _): !subtitle.isEmpty
        }
    }

    static func resolve(for model: MenuBarModel) -> HeroHeadline {
        if let port = model.conflictingPort {
            return .stopped(port: port)
        }
        if model.mode == .direct {
            return .direct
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
        let places = HeroPlace.group(exits, location: model.exitLocation(of:))
        guard let top = places.first else {
            return resolveRuleStandby(model: model)
        }
        let busiest = top.busiest

        var parts: [HeroSubtitlePart] = []
        if !busiest.isDirect {
            parts += join([
                viaDescription(busiest.via, model: model),
                marker(for: model.exitLocation(of: busiest.name), nodeName: busiest.name),
            ])
        }
        for other in places.dropFirst().prefix(2) {
            if other.busiest.isDirect {
                parts.append(.whole("\(other.label) \(percent(other.share))"))
            } else {
                parts.append(.exit(name: other.label, share: percent(other.share)))
            }
        }
        if parts.isEmpty, top.nodeCount == 1, !busiest.isDirect,
            case .measured(let measured) = model.exitLocation(of: busiest.name)
        {
            parts.append(.text(String(localized: "Exit IP \(measured.ip)", bundle: .module)))
        }
        let nodes = exits.map { "\(percent($0.share))  \(ProxyName.string($0.name))" }.joined(separator: "\n")
        return .exits(title: top.label, share: percent(top.share), subtitle: parts, nodes: nodes)
    }

    /// 规则 while idle: the exit standing ready, read like a busy top exit but with no share.
    /// With none (the main group picks 直连), the title stays empty, as in 直连 mode.
    private static func resolveRuleStandby(model: MenuBarModel) -> HeroHeadline {
        guard let standby = model.standbyExit else { return .direct }
        let location = model.exitLocation(of: standby.name)
        return .exits(
            title: HeroPlace.label(of: standby.name, at: location),
            subtitle: join([viaDescription(standby.via, model: model), marker(for: location, nodeName: standby.name)]),
            nodes: ProxyName.string(standby.name)
        )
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
                let title = String(localized: "Exits in \(country)", bundle: .module)
                let detail =
                    measured.ipAndColoDiffer
                    ? String(localized: "Routed via \(measured.placeName) · \(measured.ip)", bundle: .module)
                    : String(localized: "Exit IP \(measured.ip)", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, detail]))
            }
            if measured.ipAndColoDiffer {
                let title = String(localized: "Websites see \(country)", bundle: .module)
                let detail = String(localized: "Routed via \(measured.placeName) · \(measured.ip)", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, detail]))
            }
            if measured.hasSeveralExits {
                let title = String(localized: "\(measured.placeName) · Multiple exits", bundle: .module)
                let detail = String(localized: "Load-balanced", bundle: .module)
                return .exits(title: title, subtitle: join([viaNote, detail]))
            }
            let title = measured.placeName == country ? country : "\(measured.placeName) · \(country)"
            let detail = String(localized: "Exit IP \(measured.ip)", bundle: .module)
            return .exits(title: title, subtitle: join([viaNote, detail]))

        case .approximate(let approximation):
            let guessedPlace = HeroPlace.name(of: approximation.guess)
            let title =
                if let guessedPlace {
                    String(localized: "Near \(guessedPlace)", bundle: .module)
                } else {
                    String(localized: "Unverified exit", bundle: .module)
                }
            // Says where the guess comes from; with no guess the title already says unmeasured.
            let reason: String? =
                switch (approximation.reason, guessedPlace != nil) {
                case (.failed, true): String(localized: "Couldn't measure · Guessed from the name", bundle: .module)
                case (.failed, false): String(localized: "Couldn't measure", bundle: .module)
                case (.notProbed, true): String(localized: "Not measured yet · Guessed from the name", bundle: .module)
                case (.notProbed, false): nil
                }
            return .exits(title: title, subtitle: join([viaNote, reason]))
        }
    }

    /// The one thing worth knowing about where an exit is, beyond its place.
    private static func marker(for location: ExitLocation, nodeName: String) -> String? {
        switch location {
        case .measured(let measured):
            if measured.contradictsName, let named = HeroPlace.name(of: Places.guessPlace(fromNodeName: nodeName)) {
                return String(localized: "Name says \(named)", bundle: .module)
            }
            if measured.ipAndColoDiffer {
                return String(localized: "Routed via \(measured.placeName)", bundle: .module)
            }
            if measured.hasSeveralExits {
                return String(localized: "Multiple exits", bundle: .module)
            }
            return nil
        case .approximate:
            return String(localized: "Location not measured", bundle: .module)
        }
    }

    private static func viaDescription(_ via: [String], model: MenuBarModel) -> String? {
        guard !via.isEmpty else { return nil }
        let path = via.map { HeroPlace.label(of: $0, at: model.exitLocation(of: $0)) }.joined(separator: " → ")
        return String(localized: "via \(path)", bundle: .module)
    }

    private static func join(_ parts: [String?]) -> [HeroSubtitlePart] {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.map(HeroSubtitlePart.text)
    }

    private static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }
}

/// Where some of 规则's traffic leaves: the active exits that share one place label, so
/// the hero answers "where", not "which node".
struct HeroPlace {
    let label: String
    let share: Double
    /// The exits leaving here, busiest first; never empty.
    let exits: [ExitShare]

    var busiest: ExitShare { exits[0] }
    var nodeCount: Int { exits.count }

    /// Merges `exits`, busiest first, by label and orders the places by share, biggest
    /// first. A raw name is the node's own, so an exit known only by it stays alone.
    static func group(_ exits: [ExitShare], location: (String) -> ExitLocation) -> [HeroPlace] {
        var places: [HeroPlace] = []
        for exit in exits {
            let label = label(of: exit.name, at: location(exit.name))
            if let index = places.firstIndex(where: { $0.label == label }) {
                let place = places[index]
                places[index] = HeroPlace(label: label, share: place.share + exit.share, exits: place.exits + [exit])
            } else {
                places.append(HeroPlace(label: label, share: exit.share, exits: [exit]))
            }
        }
        return places.sorted { $0.share > $1.share }
    }

    /// 直连, the measured place, the place the name suggests, or else the raw name. A
    /// measured exit whose IP belongs elsewhere than the data centre it reaches is named by
    /// the IP's country: that is where websites see it.
    static func label(of proxyName: String, at location: ExitLocation) -> String {
        if proxyName == ExitTraffic.direct { return ProxyName.string(proxyName) }
        switch location {
        case .measured(let measured):
            return measured.ipAndColoDiffer ? Places.countryName(measured.ipCountry) : measured.placeName
        case .approximate(let approximation):
            return name(of: approximation.guess) ?? ProxyName.string(proxyName)
        }
    }

    /// The guessed city, else its country.
    static func name(of guess: Places.Guess?) -> String? {
        if let airport = guess?.airport { return Places.placeName(ofAirport: airport) }
        if let country = guess?.country { return Places.countryName(country) }
        return nil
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
