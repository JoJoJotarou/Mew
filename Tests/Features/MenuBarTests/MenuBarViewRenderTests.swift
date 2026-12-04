import AppKit
import Platform
import RenderSupport
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The panel as the menu bar shows it, shadow included. Each image is
/// `.build/renders/MenuBarViewRenderTests/<name>.png`.
@MainActor
struct MenuBarViewRenderTests {
    enum Theme: String, CaseIterable {
        case light
        case dark

        var appearance: NSAppearance.Name { self == .light ? .aqua : .darkAqua }
    }

    // MARK: Hero styles × treatments

    @Test(arguments: ChartStyle.allCases, HeroTextTreatment.allCases)
    func chartStyleAndTreatment(_ style: ChartStyle, _ treatment: HeroTextTreatment) throws {
        for theme in Theme.allCases {
            let model = makeModel(style: style, treatment: treatment)
            try renderHero(model, theme, name: "chart-\(style.rawValue)-\(treatment.rawValue)-\(theme.rawValue)")
        }
    }

    // MARK: Flight arc states

    /// Single measured exit (100% Hong Kong).
    @Test(arguments: Theme.allCases)
    func flightArcSingleExit(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .global
        try renderHero(model, theme, name: "chart-flightArc-single-\(theme.rawValue)")
    }

    /// Multiple simultaneous exits in 规则, with thickness and brightness weighted by share.
    @Test(arguments: Theme.allCases)
    func flightArcMultipleExits(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.select("🇯🇵【亚洲】东京06丨原生【2x】", in: "📱 社交媒体")
        try renderHero(model, theme, name: "chart-flightArc-multiExit-\(theme.rawValue)")
    }

    /// Relay chain: 本机 → first hop (香港) → landing exit (圣何塞), plus secondary exit.
    @Test(arguments: Theme.allCases)
    func flightArcThroughChain(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.isChainActive = true
        try renderHero(model, theme, name: "chart-flightArc-chain-\(theme.rawValue)")
    }

    /// Probe failed / unprobed: hollow dot, dashed arc, estimated place.
    @Test(arguments: Theme.allCases)
    func flightArcApproximate(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .global
        model.selectGlobal("🇯🇵【亚洲】日本01丨直连")
        try renderHero(model, theme, name: "chart-flightArc-approximate-\(theme.rawValue)")
    }

    /// IP country ≠ colo country (US IP reaching Cloudflare in Singapore).
    @Test(arguments: Theme.allCases)
    func flightArcIpColoMismatch(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .global
        model.selectGlobal("🇺🇸【北美洲】美国01原生丨直连【2x】")
        try renderHero(model, theme, name: "chart-flightArc-mismatch-ipColo-\(theme.rawValue)")
    }

    /// Node name ≠ measurement (named Korea, measured in Tokyo).
    @Test(arguments: Theme.allCases)
    func flightArcNameMismatch(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .global
        model.selectGlobal("🇰🇷【亚洲】韩国02丨直连")
        try renderHero(model, theme, name: "chart-flightArc-mismatch-name-\(theme.rawValue)")
    }

    /// Load-balanced across multiple servers (`hasSeveralExits`).
    @Test(arguments: Theme.allCases)
    func flightArcSeveralExits(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .global
        model.selectGlobal("🇸🇬【亚洲】新加坡03丨直连")
        try renderHero(model, theme, name: "chart-flightArc-severalExits-\(theme.rawValue)")
    }

    /// Idle standby route: quiet text and dashed standby arc, no packets.
    @Test(arguments: Theme.allCases)
    func flightArcIdleStandby(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.scenario = .idle
        try renderHero(model, theme, name: "chart-flightArc-idle-\(theme.rawValue)")
    }

    /// Direct mode on the map: no big title, framed around 本机 only.
    @Test(arguments: Theme.allCases)
    func flightArcDirect(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .direct
        try renderHero(model, theme, name: "chart-flightArc-direct-\(theme.rawValue)")
    }

    /// First, mid and last frames of a pan-and-zoom framing transition (Hong Kong → San Jose chain).
    @Test(arguments: Theme.allCases)
    func flightArcFramingChange(_ theme: Theme) throws {
        let heroSize = CGSize(width: PanelMetrics.width, height: PanelMetrics.heroHeight)
        let startModel = makeModel(style: .flightArc)
        startModel.mode = .global
        let startFrame = FlightArcMap.targetFrame(
            home: startModel.homePoint, routes: startModel.mapRoutes, in: heroSize)

        let endModel = makeModel(style: .flightArc)
        endModel.mode = .global
        endModel.selectGlobal("落地 · 我的 VPS")
        let endFrame = FlightArcMap.targetFrame(
            home: endModel.homePoint, routes: endModel.mapRoutes, in: heroSize)

        var midFrame = startFrame
        midFrame.centerLongitude = (startFrame.centerLongitude + endFrame.centerLongitude) / 2
        midFrame.centerLatitude = (startFrame.centerLatitude + endFrame.centerLatitude) / 2
        midFrame.degreesPerPointX = (startFrame.degreesPerPointX + endFrame.degreesPerPointX) / 2
        midFrame.degreesPerPointY = (startFrame.degreesPerPointY + endFrame.degreesPerPointY) / 2

        try renderHeroWithMapFrame(endModel, frame: startFrame, theme, name: "framing-change-first-\(theme.rawValue)")
        try renderHeroWithMapFrame(endModel, frame: midFrame, theme, name: "framing-change-mid-\(theme.rawValue)")
        try renderHeroWithMapFrame(endModel, frame: endFrame, theme, name: "framing-change-last-\(theme.rawValue)")
    }

    // MARK: Contrast verification

    /// Samples rendered pixels behind the hero's title and secondary line at the busiest
    /// chart moment (peak download + upload) across both treatments and both color schemes,
    /// asserting secondary text reaches ≥ 4.5:1 contrast.
    @Test func heroTextContrastAtBusiestMoment() throws {
        let busySamples = Array(
            repeating: TrafficSample(upload: 650_000, download: 8_000_000),
            count: TrafficSimulator.historyLength
        )
        var lines: [String] = []
        for style in [ChartStyle.dotMatrix, .curve, .flightArc] {
            for treatment in HeroTextTreatment.allCases {
                for theme in Theme.allCases {
                    let model = makeModel(style: style, treatment: treatment)
                    let headline = HeroHeadline.resolve(for: model)
                    let rects = HeroView.estimatedRects(for: headline, model: model)
                    let titleRect = try #require(rects[.title])
                    let subtitleRect = try #require(rects[.subtitle])
                    let legibility = HeroLegibility(
                        treatment: treatment,
                        textRects: Array(rects.values)
                    )
                    let isDark = theme == .dark
                    let chartPlate = ZStack(alignment: .topLeading) {
                        TrafficChart(
                            style: style,
                            samples: busySamples,
                            home: model.homePoint,
                            routes: model.mapRoutes,
                            legibility: legibility,
                            isStopped: false
                        )
                    }
                    .frame(width: PanelMetrics.width, height: PanelMetrics.heroHeight)
                    .background(PanelBackground(material: model.material))
                    .environment(\.colorScheme, isDark ? .dark : .light)

                    let bitmap = try rasterize(
                        chartPlate, size: CGSize(width: PanelMetrics.width, height: PanelMetrics.heroHeight),
                        appearance: theme.appearance)
                    let titleStats = sampleContrast(
                        in: bitmap,
                        rect: titleRect,
                        foreground: isDark ? (1, 1, 1, 0.85) : (0, 0, 0, 0.85)
                    )
                    let subtitleStats = sampleContrast(
                        in: bitmap,
                        rect: subtitleRect,
                        foreground: isDark ? (1, 1, 1, 0.68) : (0, 0, 0, 0.62)
                    )
                    lines.append(
                        String(
                            format:
                                "%@ | %@ | %@ -> title mean %.2f:1 (min %.2f:1), secondary mean %.2f:1 (min %.2f:1)",
                            style.rawValue, treatment.rawValue, theme.rawValue,
                            titleStats.mean, titleStats.p10, subtitleStats.mean, subtitleStats.p10
                        )
                    )
                    #expect(
                        titleStats.mean >= 7.0,
                        "Title contrast too low (\(titleStats.mean)) for \(style) \(treatment) \(theme)"
                    )
                    #expect(
                        subtitleStats.mean >= 4.5 && subtitleStats.p10 >= 4.4,
                        "Secondary contrast too low (mean \(subtitleStats.mean), p10 \(subtitleStats.p10)) for \(style) \(treatment) \(theme)"
                    )
                }
            }
        }
        let reportURL = try rendersDirectory().appending(path: "contrast-report.txt")
        try lines.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }

    /// The hero's second line with long verbatim exit names, at about the width the hero
    /// gives it: the names give way at their tails, every share and 直连's piece stay whole,
    /// and the line never runs past its room.
    @Test(arguments: Theme.allCases)
    func heroSharesStayWholeWithLongNames(_ theme: Theme) throws {
        let parts: [HeroSubtitlePart] = [
            .exit(name: "🇺🇸【北美洲】美国01原生丨直连【2x】超长的备注文字 Premium", share: "22%"),
            .exit(name: "🇯🇵【亚洲】东京06丨原生【2x】另一个很长的节点名字", share: "8%"),
            .whole("Direct 10%"),
        ]
        let room: CGFloat = 230
        final class Widths {
            var line: CGFloat = 0
            var ideal: CGFloat = 0
        }
        let widths = Widths()
        let line = HeroSubtitleLine(parts: parts)
        let view = VStack(alignment: .leading, spacing: 4) {
            line
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.line = $0 }
                .frame(width: room, alignment: .leading)
            // Each share alone, for the width it takes whole.
            HeroSubtitleLine(parts: [.whole("22%"), .whole("8%"), .whole("Direct 10%")])
                .fixedSize()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.ideal = $0 }
        }
        .padding(8)
        .frame(width: room + 16, alignment: .leading)
        .background(theme == .dark ? Color.black : Color.white)
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: "hero-long-exit-names-\(theme.rawValue)")
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(x: 0, y: 0, width: room + 16, height: 60)
        hosting.layoutSubtreeIfNeeded()
        #expect(widths.line > 0 && widths.line <= room, "line \(widths.line) in \(room)")
        // Each share is fixed in size, so the line fits only if every one of them is whole.
        #expect(widths.ideal > 0 && widths.ideal < room)
        let idealLine = HeroSubtitlePart.joined(parts)
        let full = (idealLine as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        #expect(full > room, "the names must not fit, or nothing truncates: \(full)")
    }

    // MARK: Materials

    @Test(arguments: PanelMaterial.allCases, Theme.allCases)
    func material(_ material: PanelMaterial, _ theme: Theme) throws {
        try renderPanel(makeModel(material: material), theme, name: "material-\(material.rawValue)-\(theme.rawValue)")
    }

    // MARK: States

    @Test(
        arguments: [
            PrototypeScenario.updateAvailable, .portConflict, .idle,
        ],
        Theme.allCases)
    func state(_ scenario: PrototypeScenario, _ theme: Theme) throws {
        let model = makeModel()
        model.scenario = scenario
        try renderPanel(model, theme, name: "state-\(scenario.rawValue)-\(theme.rawValue)")
    }

    // MARK: Groups

    /// The default panel: nothing open, the groups folded.
    @Test(arguments: Theme.allCases)
    func collapsed(_ theme: Theme) throws {
        try renderPanel(makeModel(), theme, name: "collapsed-\(theme.rawValue)")
    }

    /// 代理组 unfolded: every group under it, then the relay chain.
    @Test(arguments: Theme.allCases)
    func groupsExpanded(_ theme: Theme) throws {
        let model = makeModel()
        model.isGroupsExpanded = true
        try renderPanel(model, theme, name: "groups-expanded-\(theme.rawValue)")
    }

    /// The large provider's 22 groups unfolded at the 13" cap: top, and scrolled to the end.
    @Test(arguments: Theme.allCases)
    func manyGroups(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        try renderPanel(model, theme, maxHeight: cap, name: "many-groups-\(theme.rawValue)")
        try renderPanel(
            model, theme, maxHeight: cap, scrollAnchor: .bottom, name: "many-groups-scrolled-\(theme.rawValue)")
    }

    /// Group and node names show verbatim, flags and rates inside them; group rows draw
    /// nothing in the icon column, a flyout's member row starts its name at the gutter
    /// (no column before it), and nothing draws in the old multiplier column left of the
    /// delay.
    @Test func namesShowVerbatimWithNoIconOrMultiplier() throws {
        for scenario in [PrototypeScenario.normal, .manyGroups] {
            let names = PrototypeData.groups(for: scenario).map(\.name) + PrototypeData.nodeNames(for: scenario)
            for name in names where !ProxyName.builtIns.contains(name) {
                #expect(ProxyName.string(name) == name)
            }
        }
        let model = makeModel()
        let size = CGSize(width: PanelMetrics.width, height: PanelMetrics.rowHeight)
        let gutter = PanelMetrics.gutter
        let iconColumn = CGRect(x: gutter, y: 0, width: PanelMetrics.iconColumn, height: size.height)
        for group in model.groups {
            let row = GroupRow(model: model, group: group, scroll: MiddleScrollState())
            let bitmap = try rasterize(onWhite(row), size: size, appearance: .aqua)
            #expect(inkPixels(in: bitmap, rect: iconColumn) == 0, "\(group.name)")
        }
        let member = MemberRow(name: "A【2x】", caption: "", latency: .milliseconds(80), isSelected: false)
        let memberSize = CGSize(width: size.width, height: PanelMetrics.twoLineRowHeight)
        let bitmap = try rasterize(onWhite(member, height: memberSize.height), size: memberSize, appearance: .aqua)
        let memberLatencyLeading = size.width - gutter - PanelMetrics.latencyColumn
        let memberMultiplierColumn = CGRect(
            x: memberLatencyLeading - PanelMetrics.columnSpacing - 30, y: 0, width: 30, height: memberSize.height)
        #expect(inkPixels(in: bitmap, rect: memberMultiplierColumn) == 0)
        // The name itself, 【2x】 included, draws from the gutter: its first letter is in
        // the old icon column.
        let oldIconColumn = CGRect(x: gutter, y: 0, width: PanelMetrics.iconColumn, height: memberSize.height)
        #expect(inkPixels(in: bitmap, rect: oldIconColumn) > 10)
        #expect(inkPixels(in: bitmap, rect: CGRect(x: 0, y: 0, width: gutter - 1, height: memberSize.height)) == 0)
    }

    /// 订阅's row, 代理组's, 节点's and every bottom menu row share the row grammar: each
    /// title starts at `titleInset`, whatever the row. (The icons are centred on their own
    /// glyph in the column, so their ink starts where the SF Symbol's width and bearings
    /// put it; the frames are the same 20pt column on every row.)
    @Test func everyRowStartsItsTitleAtTheTitleInset() throws {
        let model = makeModel()
        let leading = PanelMetrics.gutter + PanelMetrics.titleInset
        let scanFrom = PanelMetrics.gutter + PanelMetrics.iconColumn + 4

        /// The leftmost ink of a row's title, in points, past its icon column.
        func titleStart(in bitmap: NSBitmapImageRep, from top: CGFloat, height: CGFloat) throws -> CGFloat {
            var x = Int(scanFrom * 2)
            while x < bitmap.pixelsWide {
                let column = CGRect(x: CGFloat(x) / 2, y: top, width: 0.5, height: height)
                if inkPixels(in: bitmap, rect: column) > 0 { return CGFloat(x) / 2 }
                x += 1
            }
            throw ScanError.noInk
        }
        enum ScanError: Error { case noInk }

        let rows: [(String, AnyView)] = [
            ("subscription", AnyView(SubscriptionMenuRow(model: model, scroll: MiddleScrollState()))),
            ("groups", AnyView(ProxyGroupsRow(model: model))),
            ("node", AnyView(GlobalNodeRow(model: model, scroll: MiddleScrollState()))),
            ("copy", AnyView(ActionRow(model: model, action: .copyProxyCommand, dismiss: {}, openSettings: {}))),
        ]
        let rowSize = CGSize(width: PanelMetrics.width, height: PanelMetrics.rowHeight)
        for (name, row) in rows {
            let bitmap = try rasterize(onWhite(row), size: rowSize, appearance: .aqua)
            let start = try titleStart(in: bitmap, from: 0, height: PanelMetrics.rowHeight)
            #expect(abs(start - leading) <= 0.5, "\(name): \(start)")
        }

        // The bottom menu's rows: 复制, 内核, 检查更新…, 设置…, 退出 Mew.
        let menu = BottomMenu(model: model, checkForUpdates: {}, openSettings: {}, quit: {}, dismiss: {})
            .frame(width: PanelMetrics.width, height: BottomMenu.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let menuSize = CGSize(width: PanelMetrics.width, height: BottomMenu.height)
        let bitmap = try rasterize(menu, size: menuSize, appearance: .aqua)
        let dividers = PanelMetrics.rowHeight * 2 + 1 + 2 * BottomMenu.dividerSpacing
        let tops: [(String, CGFloat)] = [
            ("copy", BottomMenu.verticalPadding),
            ("core", BottomMenu.verticalPadding + PanelMetrics.rowHeight),
            ("check", BottomMenu.verticalPadding + dividers),
            ("settings", BottomMenu.verticalPadding + dividers + PanelMetrics.rowHeight),
            ("quit", BottomMenu.verticalPadding + 2 * dividers),
        ]
        for (name, top) in tops {
            let start = try titleStart(in: bitmap, from: top, height: PanelMetrics.rowHeight)
            #expect(abs(start - leading) <= 0.5, "\(name): \(start)")
        }
    }

    /// A flyout's lines all start at the gutter: an action row lays its glyph at the
    /// column's leading edge, its ink level with a subscription entry's name and usage
    /// ring, which have no column before them; its title still starts at `titleInset`,
    /// the same place on every action row of the flyout, with a glyph or without one. An
    /// update row's time ends at the trailing gutter, as a menu's shortcut does.
    @Test func aFlyoutsActionIconsStartWhereItsNamesStart() throws {
        let model = makeModel()
        let gutter = PanelMetrics.gutter
        let entrySize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
        let entry = SubscriptionEntry(
            subscription: Subscription(
                name: "机场 A", updatedAt: .seconds(-180), failure: nil,
                usage: .init(
                    usedGigabytes: 38.2, totalGigabytes: 200, expiresAt: .seconds(28 * 86_400),
                    expiryDate: "12-31")),
            isCurrent: false, ago: .justNow, actions: SubscriptionEntryActions(model: model))
        let entryBitmap = try rasterize(
            entry.frame(width: entrySize.width, height: entrySize.height)
                .background(Color.white)
                .environment(\.colorScheme, .light),
            size: entrySize, appearance: .aqua)
        let namesStart = leftmostInk(in: entryBitmap, height: entrySize.height)
        #expect(namesStart == gutter, "the entry's ring and name start at the gutter: \(namesStart)")

        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.rowHeight)
        for action in PanelAction.subscriptionActions + PanelSubmenu.core.actions(in: model) {
            let row = ActionRow(
                model: model, action: action, dismiss: {}, openSettings: {}, alignsIconToGutter: true
            )
            .frame(width: rowSize.width, height: rowSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            let bitmap = try rasterize(row, size: rowSize, appearance: .aqua)
            if action.icon != nil {
                let iconStart = leftmostInk(in: bitmap, height: rowSize.height)
                #expect(abs(iconStart - namesStart) <= 1, "\(action): \(iconStart) against \(namesStart)")
            }
            let titleStart = leftmostInk(
                in: bitmap, height: rowSize.height, past: gutter + PanelMetrics.iconColumn + 4)
            #expect(
                abs(titleStart - (gutter + PanelMetrics.titleInset)) <= 0.5, "\(action) title: \(titleStart)")
            if action == .updateGeoData {
                let timeEnd = rightmostInk(in: bitmap, height: rowSize.height)
                #expect(abs(timeEnd - (rowSize.width - gutter)) <= 1.5, "time ends at \(timeEnd)")
            }
        }
    }

    /// A node row's second line is drawn from the data: its type, and UDP when it relays
    /// it (more ink, the first line unchanged); DIRECT draws no second line.
    @Test func aNodeRowDrawsItsTypeAndUDPOnTheSecondLine() throws {
        let model = makeModel()
        let size = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
        let titleLeading = PanelMetrics.gutter
        let firstLine = CGRect(
            x: titleLeading, y: PanelMetrics.twoLineVerticalPadding, width: 150, height: PanelMetrics.firstLineHeight)
        let secondLine = CGRect(
            x: titleLeading,
            y: PanelMetrics.twoLineVerticalPadding + PanelMetrics.firstLineHeight + PanelMetrics.lineSpacing,
            width: 200, height: PanelMetrics.captionHeight)
        func ink(_ name: String) throws -> (first: Int, second: Int) {
            let row = MemberRow(
                name: name, caption: NodeRows.caption(of: name, in: model), latency: nil, isSelected: false
            )
            .frame(width: size.width, height: size.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            let bitmap = try rasterize(row, size: size, appearance: .aqua)
            return (inkPixels(in: bitmap, rect: firstLine), inkPixels(in: bitmap, rect: secondLine))
        }
        // Two Vless nodes whose names differ by one digit; only the first relays UDP.
        let withUDP = try ink("🇸🇬 【亚洲】新加坡01丨Vless")
        let withoutUDP = try ink("🇸🇬 【亚洲】新加坡02丨Vless")
        #expect(withoutUDP.second > 40, "the type shows")
        #expect(withUDP.second > withoutUDP.second * 5 / 4, "UDP adds to it: \(withUDP) \(withoutUDP)")
        #expect(abs(withUDP.first - withoutUDP.first) < withoutUDP.first / 10)
        #expect(try ink("DIRECT").second == 0)
    }

    /// The selection mark is a menu's checkmark: the label color, never the system accent,
    /// in light and dark.
    @Test func theSelectionMarkIsNotTheAccentColor() throws {
        for theme in Theme.allCases {
            let isDark = theme == .dark
            let mark = SelectionMark(isOn: true)
                .frame(width: 24, height: 24)
                .background(isDark ? Color.black : Color.white)
                .environment(\.colorScheme, isDark ? .dark : .light)
            let bitmap = try rasterize(mark, size: CGSize(width: 24, height: 24), appearance: theme.appearance)
            var accent: [Int] = []
            NSAppearance(named: theme.appearance)?.performAsCurrentDrawingAppearance {
                let color = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
                accent = [color.redComponent, color.greenComponent, color.blueComponent].map { Int($0 * 255) }
            }
            let accentHex = UInt32(accent[0] << 16 | accent[1] << 8 | accent[2])
            #expect(countPixels(in: bitmap, near: accentHex) == 0, "\(theme)")
            #expect(countPixels(in: bitmap, near: 0x0A84FF) == 0, "\(theme)")
            #expect(countPixels(in: bitmap, near: 0x007AFF) == 0, "\(theme)")
            // It draws, in a neutral grey to full ink: no hue.
            var drawn = 0
            let data = try #require(bitmap.bitmapData)
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    let offset = y * bitmap.bytesPerRow + x * 4
                    let rgb = (0..<3).map { Int(data[offset + $0]) }
                    let background = isDark ? 0 : 255
                    guard rgb.contains(where: { abs($0 - background) > 40 }) else { continue }
                    drawn += 1
                    #expect((rgb.max() ?? 0) - (rgb.min() ?? 0) <= 12, "\(theme): \(rgb)")
                }
            }
            #expect(drawn > 20, "\(theme)")
        }
    }

    // MARK: Flyout

    /// The AI group's flyout alone, scrolled to its selected member, at the 13" cap: no
    /// header, the search field first.
    @Test(arguments: Theme.allCases)
    func flyoutGroup(_ theme: Theme) throws {
        try renderFlyout(makeModel(), opening: .group("🤖 AI 服务"), theme, name: "flyout-group-\(theme.rawValue)")
    }

    // MARK: Node flyout

    /// The main group's nodes, two lines each (type and UDP), in the subscription's order;
    /// the footer pinned under its divider.
    @Test(arguments: Theme.allCases)
    func flyoutNodesDefault(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group(PrototypeData.mainGroupName), theme,
            name: "flyout-nodes-default-\(theme.rawValue)")
    }

    /// Mid-test: the answers that are in show their delays, the rest still spin, and the
    /// test button spins too.
    @Test(arguments: Theme.allCases)
    func flyoutNodesTesting(_ theme: Theme) async throws {
        let clock = MockClock()
        let model = makeModel(clock: clock)
        let detail = MenuBarModel.Detail.group(PrototypeData.mainGroupName)
        model.testAll(in: detail)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(700))
        for _ in 0..<10_000 where model.testingNodes.count > 14 { await Task.yield() }
        try #require(model.testingNodes.count <= 14)
        try renderFlyout(model, opening: detail, theme, name: "flyout-nodes-testing-\(theme.rawValue)")
    }

    /// 按延迟: fastest first, timeouts then untested last, and the sort button's timer.
    @Test(arguments: Theme.allCases)
    func flyoutNodesSortedByLatency(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(order: .latency), opening: .group(PrototypeData.mainGroupName), theme,
            name: "flyout-nodes-sorted-latency-\(theme.rawValue)")
    }

    /// Sorted by name: the sort button shows the drawn A→Z glyph, never 甲乙丙.
    @Test(arguments: Theme.allCases)
    func flyoutNodesSortedByName(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(order: .name), opening: .group(PrototypeData.mainGroupName), theme,
            name: "flyout-nodes-sorted-name-\(theme.rawValue)")
    }

    /// One row under the pointer: the bolt in place of its delay.
    @Test(arguments: Theme.allCases)
    func flyoutNodesHover(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group(PrototypeData.mainGroupName), hovering: "🇭🇰【亚洲】香港04丨Vless", theme,
            name: "flyout-nodes-hover-\(theme.rawValue)")
    }

    /// The pointer on the selected row: its accent highlight, a touch stronger, and the
    /// bolt in place of its delay.
    @Test(arguments: Theme.allCases)
    func flyoutNodesHoverSelected(_ theme: Theme) throws {
        let model = makeModel()
        let selected = try #require(model.group(named: PrototypeData.mainGroupName)?.selected)
        try renderFlyout(
            model, opening: .group(PrototypeData.mainGroupName), hovering: selected, theme,
            name: "flyout-nodes-hover-selected-\(theme.rawValue)")
    }

    /// url-test: the node it uses now is marked.
    @Test(arguments: Theme.allCases)
    func flyoutNodesURLTest(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("♻️ 自动选择"), theme, name: "flyout-nodes-urltest-\(theme.rawValue)")
    }

    /// url-test with a node pinned, the longest footer.
    @Test(arguments: Theme.allCases)
    func flyoutNodesURLTestPinned(_ theme: Theme) throws {
        let model = makeModel()
        model.select("🇯🇵【亚洲】日本01丨直连", in: "♻️ 自动选择")
        try renderFlyout(model, opening: .group("♻️ 自动选择"), theme, name: "flyout-nodes-urltest-pinned-\(theme.rawValue)")
    }

    /// load-balance: no mark; a hovered row shows only the bolt.
    @Test(arguments: Theme.allCases)
    func flyoutNodesLoadBalance(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("⚖️ 负载均衡"), hovering: "🇭🇰【亚洲】香港03丨IEPL【1.5x】", theme,
            name: "flyout-nodes-loadbalance-\(theme.rawValue)")
    }

    /// 全局's flyout alone: the relay chain first, then every node.
    @Test(arguments: Theme.allCases)
    func flyoutGlobal(_ theme: Theme) throws {
        let model = makeModel()
        model.mode = .global
        try renderFlyout(model, opening: .global, theme, name: "flyout-global-\(theme.rawValue)")
    }

    /// Searched: the flyout shortens inside its window, which keeps its size.
    @Test(arguments: Theme.allCases)
    func flyoutGroupSearched(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("🤖 AI 服务"), query: "日本", theme,
            name: "flyout-group-search-\(theme.rawValue)")
    }

    @Test(arguments: Theme.allCases)
    func flyoutGroupNoMatch(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("🤖 AI 服务"), query: "火星", theme,
            name: "flyout-group-search-empty-\(theme.rawValue)")
    }

    /// The subscription flyout: the current entry checked, 机场 B failed, Nebula Cloud
    /// updating, and 机场 B under the pointer, its ↻ in place of its status.
    @Test(arguments: Theme.allCases)
    func flyoutSubscriptions(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .subscriptions, hovering: "机场 B", theme,
            name: "flyout-subscriptions-\(theme.rawValue)")
    }

    /// Every state of a subscription flyout row, one under another on the panel's
    /// material: current and healthy, current under the pointer, updating, failed (its
    /// reason in a tooltip), expiring soon, expired, little traffic left, none left, no
    /// usage from the provider, and another row under the pointer.
    @Test(arguments: Theme.allCases)
    func subscriptionFlyoutRowStates(_ theme: Theme) throws {
        let model = makeModel()
        let day: Duration = .seconds(86_400)
        func usage(_ used: Double, of total: Double, expiresIn: Duration, on date: String) -> Subscription.Usage {
            Subscription.Usage(usedGigabytes: used, totalGigabytes: total, expiresAt: expiresIn, expiryDate: date)
        }
        func entry(
            _ name: String, usage: Subscription.Usage?, failed: Bool = false, isCurrent: Bool = false,
            isUpdating: Bool = false, hovered: Bool = false, ago: Duration = .seconds(3 * 60)
        ) -> SubscriptionEntry {
            let subscription = Subscription(
                name: name, updatedAt: .zero - ago, failure: failed ? .init(reason: .timedOut, at: .zero - ago) : nil,
                usage: usage)
            return SubscriptionEntry(
                subscription: subscription, isCurrent: isCurrent, isUpdating: isUpdating,
                expiryAlert: usage?.expiryAlert(now: .zero), ago: SubscriptionText.Ago(ago),
                isHoveredOverride: hovered, actions: SubscriptionEntryActions(model: model))
        }
        let entries = [
            entry("机场 A", usage: usage(38.2, of: 200, expiresIn: day * 28, on: "12-31"), isCurrent: true),
            entry(
                "机场 A", usage: usage(38.2, of: 200, expiresIn: day * 28, on: "12-31"), isCurrent: true,
                hovered: true),
            entry(
                "Nebula Cloud", usage: usage(88.2, of: 200, expiresIn: day * 88, on: "03-01"), isUpdating: true,
                ago: .seconds(26 * 3600)),
            entry(
                "机场 B", usage: usage(20.4, of: 100, expiresIn: day * 60, on: "02-01"), failed: true,
                ago: .seconds(3 * 3600)),
            entry("备用 · 低倍率", usage: usage(12, of: 50, expiresIn: day * 3, on: "12-06"), ago: .seconds(5 * 3600)),
            entry("过期机场", usage: usage(12, of: 50, expiresIn: .zero - day, on: "12-02"), ago: .seconds(30)),
            entry(
                "超长名字的备用订阅服务 Premium Unlimited Edition", usage: usage(940, of: 1000, expiresIn: day * 209, on: "06-30")),
            entry("用完了", usage: usage(100, of: 100, expiresIn: day * 20, on: "12-23"), ago: .seconds(9 * 86_400)),
            entry("朋友分享", usage: nil, ago: .seconds(7 * 3600)),
            entry("公司专线", usage: usage(310, of: 1000, expiresIn: day * 150, on: "05-02"), hovered: true),
        ]
        let insets = PanelMetrics.shadowInsets
        let view = VStack(spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                entries[index]
                    .frame(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
            }
        }
        .padding(.vertical, DetailList.topPadding)
        .frame(width: PanelMetrics.flyoutWidth)
        .panelChrome(material: .gradient, isDark: theme == .dark)
        .padding(EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: "subscription-flyout-row-states-\(theme.rawValue)")
    }

    /// The panel and the AI group's flyout as they sit on a 13" screen, the flyout's
    /// search field level with the open row: on the right where it fits, and on the left
    /// for a panel near the screen's right edge.
    @Test(arguments: Theme.allCases)
    func onScreenGroup(_ theme: Theme) throws {
        for spot in [PanelSpot.roomOnTheRight, .nearTheRightEdge] {
            let model = makeModel()
            model.isGroupsExpanded = true
            try renderOnScreen(
                model, opening: .group("🤖 AI 服务"), at: spot, theme,
                name: "onscreen-group-\(spot == .roomOnTheRight ? "right" : "left")-\(theme.rawValue)")
        }
    }

    /// The subscription flyout beside its row, with an update available, so the selection
    /// mark shows next to the accent badge.
    @Test(arguments: Theme.allCases)
    func onScreenSubscriptions(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .updateAvailable
        try renderOnScreen(
            model, opening: .subscriptions, at: .roomOnTheRight, hovering: "机场 B", theme,
            name: "onscreen-subscriptions-\(theme.rawValue)")
    }

    /// The large provider: every group unfolded, the middle scrolled, and Netflix's 42
    /// members in a flyout at the cap.
    @Test(arguments: Theme.allCases)
    func manyGroupsOnScreen(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .manyGroups
        model.isGroupsExpanded = true
        try renderOnScreen(
            model, opening: .group("🎬 Netflix"), scrolledTo: 200, theme, name: "many-onscreen-group-\(theme.rawValue)")
    }

    @Test(arguments: Theme.allCases)
    func manyGroupsOnScreenSubscriptions(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .manyGroups
        try renderOnScreen(
            model, opening: .subscriptions, theme, name: "many-onscreen-subscriptions-\(theme.rawValue)")
    }

    // MARK: Bottom menu

    /// Each submenu's flyout beside its row.
    @Test(arguments: PanelSubmenu.allCases, Theme.allCases)
    func submenu(_ submenu: PanelSubmenu, _ theme: Theme) throws {
        try renderOnScreen(
            makeModel(), opening: .menu(submenu), at: .roomOnTheRight, theme,
            name: "onscreen-menu-\(submenu)-\(theme.rawValue)")
    }

    /// 内核 for a config with no providers and no fake-ip: those rows are left out.
    @Test(arguments: Theme.allCases)
    func coreSubmenuForAPlainConfig(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .manyGroups
        try renderOnScreen(
            model, opening: .menu(.core), at: .roomOnTheRight, theme, name: "onscreen-menu-core-plain-\(theme.rawValue)"
        )
    }

    /// The update badge sits on 检查更新… only while an update is available: the system
    /// accent shows in the bottom menu then, and nowhere in it otherwise.
    @Test func theUpdateBadgeShowsOnlyWithAnUpdate() throws {
        for theme in Theme.allCases {
            var accentPixels: [Bool: Int] = [:]
            var resolved: NSColor?
            try #require(NSAppearance(named: theme.appearance)).performAsCurrentDrawingAppearance {
                resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB)
            }
            let accent = try #require(resolved)
            let accentHex =
                UInt32((accent.redComponent * 255).rounded()) << 16
                | UInt32((accent.greenComponent * 255).rounded()) << 8
                | UInt32((accent.blueComponent * 255).rounded())
            for hasUpdate in [false, true] {
                let model = makeModel()
                if hasUpdate { model.scenario = .updateAvailable }
                let menu = BottomMenu(model: model, checkForUpdates: {}, openSettings: {}, quit: {}, dismiss: {})
                    .frame(width: PanelMetrics.width)
                    .environment(\.colorScheme, theme == .dark ? .dark : .light)
                let size = CGSize(width: PanelMetrics.width, height: BottomMenu.height)
                let bitmap = try rasterize(menu, size: size, appearance: theme.appearance)
                accentPixels[hasUpdate] = countPixels(in: bitmap, near: accentHex)
            }
            #expect(accentPixels[false] == 0, "\(theme)")
            #expect((accentPixels[true] ?? 0) > 200, "\(theme): \(accentPixels)")
        }
    }

    /// Text on an accent fill is white, like a selected menu item, on the deep accents, and
    /// turns dark where white would drop under 3:1: macOS's accents, light and dark.
    @Test func accentInkStaysLegibleOnEveryAccent() {
        let white: [UInt32] = [0x007AFF, 0x0A84FF, 0x953D96, 0xA550A7, 0xF74F9E, 0xE0383E, 0xFF453A, 0x8C8C8C]
        let dark: [UInt32] = [0xFFC600, 0xFFD60A, 0xF7821B, 0x62BA46, 0x989898]
        func usesDarkInk(_ hex: UInt32) -> Bool {
            let channel = { (shift: UInt32) in CGFloat((hex >> shift) & 0xFF) / 255 }
            return PanelColor.usesDarkInk(
                onLuminance: PanelColor.relativeLuminance(red: channel(16), green: channel(8), blue: channel(0)))
        }
        for hex in white { #expect(!usesDarkInk(hex), "\(String(hex, radix: 16))") }
        for hex in dark { #expect(usesDarkInk(hex), "\(String(hex, radix: 16))") }
    }

    /// The selection wash reads on every macOS accent, light and dark: it moves the
    /// panel's base at least as far as blue's does, so it shows; it is no more than about a
    /// third opaque, so the name on it keeps its contrast; under the pointer it grows; and
    /// on graphite, the one accent without a hue, it is a clearly bigger step than the grey
    /// hover's.
    @Test func theSelectionWashReadsOnEveryAccent() {
        let light: [UInt32] = [0x007AFF, 0x953D96, 0xF74F9E, 0xE0383E, 0xF7821B, 0xFFC600, 0x62BA46, 0x8C8C8C]
        let dark: [UInt32] = [0x0A84FF, 0xA550A7, 0xFF375F, 0xFF453A, 0xFF9F0A, 0xFFD60A, 0x32D74B, 0x989898]
        for (isDark, accents) in [(false, light), (true, dark)] {
            let baseLuminance = isDark ? PanelColor.darkBaseLuminance : PanelColor.lightBaseLuminance
            // The grey hover: 5% black on light, 7% white on dark.
            let hoverStep = isDark ? 0.07 * (1 - baseLuminance) : 0.05 * baseLuminance
            for hex in accents {
                let channel = { (shift: UInt32) in CGFloat((hex >> shift) & 0xFF) / 255 }
                let (red, green, blue) = (channel(16), channel(8), channel(0))
                let luminance = PanelColor.relativeLuminance(red: red, green: green, blue: blue)
                let alpha = PanelColor.selectionAlpha(
                    red: red, green: green, blue: blue, isDark: isDark, isHovered: false)
                let hovered = PanelColor.selectionAlpha(
                    red: red, green: green, blue: blue, isDark: isDark, isHovered: true)
                let step = alpha * abs(luminance - baseLuminance)
                let label = "\(isDark ? "dark" : "light") \(String(hex, radix: 16)): \(alpha)"
                #expect(alpha >= (isDark ? 0.22 : 0.14), "\(label)")
                #expect(alpha <= 0.36, "\(label)")
                #expect(step >= (isDark ? 0.049 : 0.099), "\(label)")
                #expect(hovered > alpha * 1.3, "\(label)")
                if max(red, green, blue) - min(red, green, blue) < 0.08 {
                    #expect(step >= 1.4 * hoverStep, "\(label): \(step) vs hover \(hoverStep)")
                }
            }
        }
        // Blue, the default, is exactly the 14% and 22% wash.
        #expect(
            abs(PanelColor.selectionAlpha(red: 0, green: 0x7A / 255, blue: 1, isDark: false, isHovered: false) - 0.14)
                < 0.005)
        #expect(
            abs(
                PanelColor.selectionAlpha(red: 0x0A / 255, green: 0x84 / 255, blue: 1, isDark: true, isHovered: false)
                    - 0.22)
                < 0.005)
    }

    // MARK: Subscription row

    /// The subscription row in each state, one under another on the panel's material:
    /// usage, updating, failed, expiring soon, traffic nearly gone (with a long name that
    /// gives way first).
    @Test(arguments: Theme.allCases)
    func subscriptionRowStates(_ theme: Theme) throws {
        let names = [
            PrototypeData.subscriptionName, PrototypeData.updatingSubscriptionName, "机场 B", "备用 · 低倍率",
            "超长名字的备用订阅服务 Premium",
        ]
        let models = names.map { name in
            let model = makeModel()
            model.selectSubscription(name)
            return model
        }
        #expect(
            models.map { $0.currentSubscription.flatMap($0.badge) } == [
                nil, .updating, .failed, .expiresSoon(days: 3), .lowTraffic(percentLeft: 6),
            ])
        let insets = PanelMetrics.shadowInsets
        let view = VStack(spacing: 0) {
            ForEach(models.indices, id: \.self) { index in
                SubscriptionMenuRow(model: models[index], scroll: MiddleScrollState())
            }
        }
        .padding(.vertical, PanelMiddle.verticalPadding)
        .frame(width: PanelMetrics.width)
        .panelChrome(material: .gradient, isDark: theme == .dark)
        .padding(EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: "subscription-row-states-\(theme.rawValue)")
    }

    /// A long-named current subscription: its name truncates, its badge never does.
    @Test(arguments: Theme.allCases)
    func longSubscriptionName(_ theme: Theme) throws {
        let model = makeModel()
        model.selectSubscription("超长名字的备用订阅服务 Premium")
        try renderPanel(model, theme, maxHeight: cap, name: "subscription-long-name-\(theme.rawValue)")
    }

    // MARK: Modes

    /// 全局: measured location in the hero, 节点 with the pick and its delay.
    @Test(arguments: Theme.allCases)
    func globalMode(_ theme: Theme) throws {
        let model = makeModel()
        model.mode = .global
        try renderPanel(model, theme, maxHeight: cap, name: "mode-global-\(theme.rawValue)")
    }

    /// 节点's flyout beside its row: the search field first, the relay chain, then
    /// every node.
    @Test(arguments: Theme.allCases)
    func globalFlyout(_ theme: Theme) throws {
        let model = makeModel()
        model.mode = .global
        try renderOnScreen(
            model, opening: .global, at: .roomOnTheRight, theme, name: "onscreen-global-\(theme.rawValue)")
    }

    @Test(arguments: Theme.allCases)
    func directMode(_ theme: Theme) throws {
        let model = makeModel()
        model.mode = .direct
        try renderPanel(model, theme, name: "mode-direct-\(theme.rawValue)")
    }

    // MARK: Settings

    @Test(arguments: Theme.allCases)
    func settingsPane(_ theme: Theme) throws {
        try render(
            PanelSettingsView(model: makeModel()),
            appearance: theme.appearance,
            function: "settings-panel-\(theme.rawValue)"
        )
    }

    // MARK: Helpers

    /// The panel's cap on a 13" screen.
    private let cap = TestScreen.thirteenInch.cap

    private func makeModel(
        style: ChartStyle = .curve,
        material: PanelMaterial = .gradient,
        treatment: HeroTextTreatment = .topFade,
        order: NodeOrder = .subscription,
        clock: MockClock = MockClock()
    ) -> MenuBarModel {
        let preferences = MockPreferencesStore()
        preferences[.chartStyle] = style
        preferences[.panelMaterial] = material
        preferences[.heroTextTreatment] = treatment
        preferences[.nodeOrder] = order
        return MenuBarModel(platform: .mock(preferences: preferences, clock: clock))
    }

    /// Renders the panel at its laid-out height (plus its shadow's room), measured first.
    private func renderPanel(
        _ model: MenuBarModel,
        _ theme: Theme,
        maxHeight: CGFloat = 2000,
        scrollAnchor: UnitPoint? = nil,
        name: String
    ) throws {
        let height = HeightProbe()
        func view() -> MenuBarView {
            MenuBarView(
                model: model, maxHeight: maxHeight, scrollAnchor: scrollAnchor, partFramesChanged: nil,
                panelHeightChanged: { height.value = $0 }, dismiss: {})
        }
        let insets = PanelMetrics.shadowInsets
        let width = PanelMetrics.width + insets.left + insets.right
        let probe = NSHostingView(rootView: view())
        probe.frame = CGRect(x: 0, y: 0, width: width, height: maxHeight + insets.top + insets.bottom)
        probe.layoutSubtreeIfNeeded()
        try #require(height.value > 0)
        try render(
            view(),
            size: CGSize(width: width, height: height.value + insets.top + insets.bottom),
            appearance: theme.appearance,
            inWindow: scrollAnchor != nil,
            function: name
        )
    }

    private struct Scene {
        let mainWindow: NSRect
        let placement: FlyoutPlacement
        let scrollAnchor: UnitPoint?
    }

    /// Where the panel sits on the 13" screen, which decides the flyout's side.
    enum PanelSpot {
        /// Under a status item near the screen's right edge: the flyout opens on the left.
        case nearTheRightEdge
        /// Further left, with room for the flyout on the right.
        case roomOnTheRight

        var gapToTheRightEdge: CGFloat { self == .nearTheRightEdge ? 120 : 400 }
    }

    private func scene(
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, at spot: PanelSpot = .nearTheRightEdge,
        scrolledTo offset: CGFloat?
    ) throws -> Scene {
        let screen = TestScreen.thirteenInch
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, maxHeight: screen.cap, scroll: scroll)
        var scrollAnchor: UnitPoint?
        if let offset {
            let scrollView = try #require(panel.scrollViews.first)
            let range = (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height
            try #require(range > offset)
            panel.scrollMiddle(to: offset)
            scrollAnchor = UnitPoint(x: 0, y: offset / range)
        }
        let height = try #require(panel.reports.last)
        if case .menu(let submenu) = detail {
            let bottomMenu = try #require(panel.parts[.bottomMenu])
            model.toggleDetail(detail, anchor: bottomMenu.minY + BottomMenu.rowOffset(of: submenu))
        } else {
            model.toggleDetail(detail, anchor: scroll.anchor(for: detail))
        }
        let insets = PanelMetrics.shadowInsets
        let width = PanelMetrics.width
        let main = NSRect(
            x: screen.visibleFrame.maxX - PanelMetrics.screenMargin - width - spot.gapToTheRightEdge,
            y: screen.panelTop - height,
            width: width, height: height)
        let placement = FlyoutPlacement(
            mainPanelFrame: main, rowTop: main.maxY - model.detailAnchor,
            contentHeight: FlyoutPlacement.contentHeight(of: detail, in: model, cappedAt: screen.cap),
            maxHeight: screen.cap,
            visibleFrame: screen.visibleFrame)
        let mainWindow = NSRect(
            x: main.minX - insets.left, y: main.minY - insets.bottom, width: width + insets.left + insets.right,
            height: height + insets.top + insets.bottom)
        #expect(placement.side == (spot == .roomOnTheRight ? .right : .left))
        return Scene(mainWindow: mainWindow, placement: placement, scrollAnchor: scrollAnchor)
    }

    private func flyoutView(
        _ model: MenuBarModel, _ detail: MenuBarModel.Detail, _ placement: FlyoutPlacement, hovering: String? = nil
    )
        -> FlyoutView
    {
        FlyoutView(
            model: model, detail: detail, placement: placement, presentation: FlyoutPresentation(isShown: true),
            hoveredEntryID: hovering, heightChanged: { _ in }, dismiss: {})
    }

    /// The flyout alone, its whole window: a search leaves transparent room below it.
    private func renderFlyout(
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, query: String = "", hovering: String? = nil,
        _ theme: Theme, name: String
    ) throws {
        let scene = try scene(model, opening: detail, scrolledTo: nil)
        model.memberQuery = query
        try render(
            flyoutView(model, detail, scene.placement, hovering: hovering), size: scene.placement.windowFrame.size,
            appearance: theme.appearance, inWindow: query.isEmpty, function: name)
    }

    /// The panel and its flyout side by side, cropped to the two windows.
    private func renderOnScreen(
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, at spot: PanelSpot = .nearTheRightEdge,
        scrolledTo offset: CGFloat? = nil, hovering: String? = nil, _ theme: Theme, name: String
    ) throws {
        let scene = try scene(model, opening: detail, at: spot, scrolledTo: offset)
        let flyoutWindow = scene.placement.windowFrame
        let canvas = scene.mainWindow.union(flyoutWindow)
        let view = ZStack(alignment: .topLeading) {
            MenuBarView(
                model: model, maxHeight: TestScreen.thirteenInch.cap, scrollAnchor: scene.scrollAnchor,
                partFramesChanged: nil, panelHeightChanged: { _ in }, dismiss: {}
            )
            .frame(width: scene.mainWindow.width, height: scene.mainWindow.height)
            .offset(x: scene.mainWindow.minX - canvas.minX, y: canvas.maxY - scene.mainWindow.maxY)
            flyoutView(model, detail, scene.placement, hovering: hovering)
                .frame(width: flyoutWindow.width, height: flyoutWindow.height)
                .offset(x: flyoutWindow.minX - canvas.minX, y: canvas.maxY - flyoutWindow.maxY)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        try render(view, size: canvas.size, appearance: theme.appearance, inWindow: true, function: name)
    }

    private final class HeightProbe {
        var value: CGFloat = 0
    }

    /// The panel cut off below the controls, so hero styles and states compare side by side.
    private func renderHero(_ model: MenuBarModel, _ theme: Theme, name: String) throws {
        try render(
            MenuBarView(model: model, maxHeight: 264, panelHeightChanged: { _ in }, dismiss: {}),
            appearance: theme.appearance,
            function: name
        )
    }

    /// Renders the hero at a specific interpolated `MapFrame` for pan/zoom inspection.
    private func renderHeroWithMapFrame(
        _ model: MenuBarModel, frame: MapFrame, _ theme: Theme, name: String
    ) throws {
        let insets = PanelMetrics.shadowInsets
        let isDark = theme == .dark
        let view = VStack(spacing: 0) {
            HeroView(model: model, openSettings: {}, mapFrameOverride: frame)
            ControlsSection(model: model)
        }
        .frame(width: PanelMetrics.width)
        .panelChrome(material: model.material, isDark: isDark)
        .padding(
            EdgeInsets(
                top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right
            )
        )
        .environment(\.colorScheme, isDark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: name)
    }

    // MARK: Pixel contrast helpers

    private func rasterize(
        _ view: some View, size: CGSize, appearance: NSAppearance.Name
    ) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width * 2),
                pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    private func sampleContrast(
        in bitmap: NSBitmapImageRep,
        rect: CGRect,
        foreground: (r: Double, g: Double, b: Double, a: Double)
    ) -> (mean: Double, p10: Double) {
        guard let data = bitmap.bitmapData else { return (0, 0) }
        let bytesPerRow = bitmap.bytesPerRow
        let minX = max(Int((rect.minX * 2).rounded(.down)), 0)
        let maxX = min(Int((rect.maxX * 2).rounded(.up)), bitmap.pixelsWide)
        let minY = max(Int((rect.minY * 2).rounded(.down)), 0)
        let maxY = min(Int((rect.maxY * 2).rounded(.up)), bitmap.pixelsHigh)
        guard maxX > minX, maxY > minY else { return (0, 0) }

        var ratios: [Double] = []
        ratios.reserveCapacity((maxX - minX) * (maxY - minY))
        for y in minY..<maxY {
            let rowOffset = y * bytesPerRow
            for x in minX..<maxX {
                let offset = rowOffset + x * 4
                let bgR = Double(data[offset]) / 255.0
                let bgG = Double(data[offset + 1]) / 255.0
                let bgB = Double(data[offset + 2]) / 255.0
                let fgR = foreground.a * foreground.r + (1 - foreground.a) * bgR
                let fgG = foreground.a * foreground.g + (1 - foreground.a) * bgG
                let fgB = foreground.a * foreground.b + (1 - foreground.a) * bgB
                let lBg = relativeLuminance(r: bgR, g: bgG, b: bgB)
                let lFg = relativeLuminance(r: fgR, g: fgG, b: fgB)
                let lighter = max(lBg, lFg)
                let darker = min(lBg, lFg)
                ratios.append((lighter + 0.05) / (darker + 0.05))
            }
        }
        ratios.sort()
        let mean = ratios.reduce(0, +) / Double(ratios.count)
        let p10 = ratios[ratios.count / 10]
        return (mean, p10)
    }

    private func onWhite(_ row: some View, height: CGFloat = PanelMetrics.rowHeight) -> some View {
        row.frame(width: PanelMetrics.width, height: height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
    }

    /// A provider that sends no usage leaves the ring out and says so where the ring and
    /// the quota go, in the row's quietest ink; the update time keeps its place at the end.
    @Test func anEntryWithoutUsageSaysSoOnItsSecondLine() throws {
        let model = makeModel()
        let size = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
        func row(usage: Subscription.Usage?) -> some View {
            SubscriptionEntry(
                subscription: Subscription(name: "朋友分享", updatedAt: .seconds(-3600), failure: nil, usage: usage),
                isCurrent: false, ago: .relative("1 hour ago"), actions: SubscriptionEntryActions(model: model)
            )
            .frame(width: size.width, height: size.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }
        let captionTop = PanelMetrics.twoLineVerticalPadding + PanelMetrics.firstLineHeight + PanelMetrics.lineSpacing
        let leading = CGRect(
            x: PanelMetrics.gutter, y: captionTop - 1, width: 100, height: PanelMetrics.captionHeight + 2)
        let trailing = CGRect(
            x: size.width - PanelMetrics.gutter - 100, y: captionTop - 1, width: 100,
            height: PanelMetrics.captionHeight + 2)

        let withoutUsage = try rasterize(row(usage: nil), size: size, appearance: .aqua)
        // The words stand where the ring and the quota go, from the gutter.
        #expect(inkPixels(in: withoutUsage, rect: leading) > 40, "the row says there is no usage")
        #expect(inkPixels(in: withoutUsage, rect: trailing) > 20, "the update time keeps its place")

        let withUsage = try rasterize(
            row(
                usage: .init(
                    usedGigabytes: 1.9, totalGigabytes: 60, expiresAt: .seconds(30 * 86_400), expiryDate: "12-31")),
            size: size, appearance: .aqua)
        #expect(
            darkestLuminance(in: withoutUsage, rect: leading) > darkestLuminance(in: withUsage, rect: leading) + 0.1,
            "the words use the quietest ink, under the quota's")
    }

    /// Pixels in `rect` (points, top-left origin) visibly darker than white.
    private func inkPixels(in bitmap: NSBitmapImageRep, rect: CGRect) -> Int {
        guard let data = bitmap.bitmapData else { return 0 }
        var count = 0
        for y in Int(rect.minY * 2)..<min(Int(rect.maxY * 2), bitmap.pixelsHigh) {
            for x in Int(rect.minX * 2)..<min(Int(rect.maxX * 2), bitmap.pixelsWide) {
                let offset = y * bitmap.bytesPerRow + x * 4
                if (0..<3).contains(where: { data[offset + $0] < 235 }) { count += 1 }
            }
        }
        return count
    }

    /// The leftmost ink column of `height` points from `top`, in points, scanning from
    /// `past` on; -1 when the band holds no ink.
    private func leftmostInk(in bitmap: NSBitmapImageRep, height: CGFloat, past startX: CGFloat = 0) -> CGFloat {
        var x = Int(startX * 2)
        while x < bitmap.pixelsWide {
            let column = CGRect(x: CGFloat(x) / 2, y: 0, width: 0.5, height: height)
            if inkPixels(in: bitmap, rect: column) > 0 { return CGFloat(x) / 2 }
            x += 1
        }
        return -1
    }

    /// The rightmost ink column of `height` points, in points (its right edge); -1 when
    /// the band holds no ink.
    private func rightmostInk(in bitmap: NSBitmapImageRep, height: CGFloat) -> CGFloat {
        var x = bitmap.pixelsWide - 1
        while x >= 0 {
            let column = CGRect(x: CGFloat(x) / 2, y: 0, width: 0.5, height: height)
            if inkPixels(in: bitmap, rect: column) > 0 { return CGFloat(x + 1) / 2 }
            x -= 1
        }
        return -1
    }

    /// The darkest pixel's luminance in `rect` (points, top-left origin), 0...1.
    private func darkestLuminance(in bitmap: NSBitmapImageRep, rect: CGRect) -> Double {
        guard let data = bitmap.bitmapData else { return 1 }
        var darkest = 1.0
        for y in Int(rect.minY * 2)..<min(Int(rect.maxY * 2), bitmap.pixelsHigh) {
            for x in Int(rect.minX * 2)..<min(Int(rect.maxX * 2), bitmap.pixelsWide) {
                let offset = y * bitmap.bytesPerRow + x * 4
                let (red, green, blue) = (Double(data[offset]), Double(data[offset + 1]), Double(data[offset + 2]))
                darkest = min(darkest, relativeLuminance(r: red / 255, g: green / 255, b: blue / 255))
            }
        }
        return darkest
    }

    /// Pixels within a small distance of `hex`, e.g. the system accent.
    private func countPixels(in bitmap: NSBitmapImageRep, near hex: UInt32) -> Int {
        guard let data = bitmap.bitmapData else { return 0 }
        let target = [Int((hex >> 16) & 0xFF), Int((hex >> 8) & 0xFF), Int(hex & 0xFF)]
        var count = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let offset = y * bitmap.bytesPerRow + x * 4
                let distance = (0..<3).map { abs(Int(data[offset + $0]) - target[$0]) }.max() ?? 255
                if distance <= 24 { count += 1 }
            }
        }
        return count
    }

    private func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private func rendersDirectory(filePath: String = #filePath) throws -> URL {
        let file = URL(filePath: filePath)
        var root = file.deletingLastPathComponent()
        while root.lastPathComponent != "Tests" {
            try #require(root.pathComponents.count > 1)
            root.deleteLastPathComponent()
        }
        let directory = root.deletingLastPathComponent()
            .appending(path: ".build/renders/\(file.deletingPathExtension().lastPathComponent)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
