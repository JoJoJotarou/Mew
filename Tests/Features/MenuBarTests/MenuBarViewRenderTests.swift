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

    /// Direct mode on the map: this Mac's own exit as the title, framed around 本机 alone
    /// with no arc.
    @Test(arguments: Theme.allCases)
    func flightArcDirect(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .direct
        try renderHero(model, theme, name: "chart-flightArc-direct-\(theme.rawValue)")
    }

    /// Direct mode before this Mac's exit is measured: the title names the route.
    @Test(arguments: Theme.allCases)
    func flightArcDirectUnmeasured(_ theme: Theme) throws {
        let model = makeModel(style: .flightArc)
        model.mode = .direct
        model.directProbes = []
        try renderHero(model, theme, name: "chart-flightArc-direct-unmeasured-\(theme.rawValue)")
    }

    /// First, mid and last frames of a pan-and-zoom framing transition (Hong Kong → San Jose).
    @Test(arguments: Theme.allCases)
    func flightArcFramingChange(_ theme: Theme) throws {
        let heroSize = CGSize(width: PanelMetrics.width, height: PanelMetrics.heroHeight)
        let startModel = makeModel(style: .flightArc)
        startModel.mode = .global
        let startFrame = FlightArcMap.targetFrame(
            home: startModel.homePoint, routes: startModel.mapRoutes, in: heroSize)

        let endModel = makeModel(style: .flightArc)
        endModel.mode = .global
        endModel.selectGlobal("🇺🇸【北美洲】圣何塞04丨IEPL【3x】限时特价 CN2 GIA 专线 Premium")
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
                    .background(PanelBackground(material: model.material, systemMaterial: model.systemMaterial))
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

    /// The default panel: nothing open.
    @Test(arguments: Theme.allCases)
    func collapsed(_ theme: Theme) throws {
        try renderPanel(makeModel(), theme, name: "collapsed-\(theme.rawValue)")
    }

    /// Group and node names show verbatim, flags and rates inside them; group rows have no
    /// icon column, their names start at the gutter; a flyout's member row starts its name
    /// right after its check slot, which stays empty on a row that is not the pick, and
    /// nothing draws in the old multiplier column left of the delay.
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
        for group in model.groups {
            let bitmap = try rasterize(onWhite(groupRow(model, group)), size: size, appearance: .aqua)
            let nameStart = leftmostInk(in: bitmap, height: size.height)
            // At the gutter, give or take the leading emoji's own side bearing; far short
            // of where a 20pt icon column would put it.
            #expect(nameStart >= gutter - 1 && nameStart <= gutter + 5, "\(group.name): \(nameStart)")
        }
        let member = MemberRow(name: "A【2x】", caption: "", latency: .milliseconds(80), isSelected: false)
        let memberSize = CGSize(width: size.width, height: NodeRows.rowHeight)
        let bitmap = try rasterize(onWhite(member, height: memberSize.height), size: memberSize, appearance: .aqua)
        let memberLatencyLeading = size.width - gutter - PanelMetrics.latencyColumn
        let memberMultiplierColumn = CGRect(
            x: memberLatencyLeading - PanelMetrics.columnSpacing - 30, y: 0, width: 30, height: memberSize.height)
        #expect(inkPixels(in: bitmap, rect: memberMultiplierColumn) == 0)
        // The name itself, 【2x】 included, draws at the gutter, with no check slot before it.
        let nameStart = gutter
        #expect(abs(leftmostInk(in: bitmap, height: memberSize.height) - nameStart) <= 1)
        #expect(inkPixels(in: bitmap, rect: CGRect(x: 0, y: 0, width: nameStart - 1, height: memberSize.height)) == 0)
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
            ("groups", AnyView(ProxyGroupsRow(model: model, scroll: MiddleScrollState()))),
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

    /// The subscription flyout's rail: each entry's usage ring is centred in it, the
    /// entry's name starts one column space past it, with usage info or without; the
    /// actions under the entries centre their symbols in the same rail and start their
    /// titles where the names start.
    @Test func theSubscriptionFlyoutsRailLinesUpRingsIconsAndNames() throws {
        let model = makeModel()
        let gutter = PanelMetrics.gutter
        let rail = PanelMetrics.railWidth
        let entrySize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.twoLineRowHeight)
        let expectedNamesStart = gutter + rail + PanelMetrics.columnSpacing
        var namesStarts: [CGFloat] = []
        let usage = Subscription.Usage(
            usedGigabytes: 38.2, totalGigabytes: 200, expiresAt: .seconds(28 * 86_400), expiryDate: "12-31")
        for usage in [usage, nil] {
            let entry = SubscriptionEntry(
                subscription: Subscription(name: "机场 A", updatedAt: .seconds(-180), failure: nil, usage: usage),
                isCurrent: false, ago: .justNow, actions: SubscriptionEntryActions(model: model))
            let bitmap = try rasterize(
                entry.frame(width: entrySize.width, height: entrySize.height)
                    .background(PanelColor.solidBase)
                    .environment(\.colorScheme, .light),
                size: entrySize, appearance: .aqua)
            let ringStart = leftmostInk(in: bitmap, height: entrySize.height)
            let ringEnd = rightmostInk(in: bitmap, height: entrySize.height, before: gutter + rail + 2)
            // The dotted track runs on the ring's centreline, inside its outer edge.
            let inset = (rail - UsageRing.diameter) / 2 + (usage == nil ? UsageRing.lineWidth / 2 : 0)
            #expect(abs(ringStart - (gutter + inset)) <= 1, "the ring starts: \(ringStart)")
            #expect(abs(ringEnd - (gutter + rail - inset)) <= 1, "the ring ends: \(ringEnd)")
            let namesStart = leftmostInk(in: bitmap, height: entrySize.height, past: gutter + rail + 2)
            #expect(abs(namesStart - expectedNamesStart) <= 1, "name: \(namesStart)")
            namesStarts.append(namesStart)
        }
        #expect(namesStarts[0] == namesStarts[1], "with usage and without: \(namesStarts)")

        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.rowHeight)
        for action in PanelAction.subscriptionActions {
            let row = ActionRow(
                model: model, action: action, dismiss: {}, openSettings: {}, iconPlacement: .subscriptionRail
            )
            .frame(width: rowSize.width, height: rowSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            let bitmap = try rasterize(row, size: rowSize, appearance: .aqua)
            let iconStart = leftmostInk(in: bitmap, height: rowSize.height)
            let iconEnd = rightmostInk(in: bitmap, height: rowSize.height, before: gutter + rail)
            let iconCentre = (iconStart + iconEnd) / 2
            #expect(abs(iconCentre - (gutter + rail / 2)) <= 1, "\(action) icon centre: \(iconCentre)")
            let titleStart = leftmostInk(in: bitmap, height: rowSize.height, past: gutter + rail + 2)
            #expect(abs(titleStart - namesStarts[0]) <= 1, "\(action) title: \(titleStart) against \(namesStarts)")
        }
    }

    /// A submenu flyout's lines all start at the gutter: an action row lays its glyph at
    /// the column's leading edge, its ink on the gutter; its title still starts at
    /// `titleInset`, the same place on every action row, with a glyph or without one. An
    /// update row's time ends at the trailing gutter, as a menu's shortcut does.
    @Test func aSubmenusActionIconsStartAtTheGutter() throws {
        let model = makeModel()
        let gutter = PanelMetrics.gutter
        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.rowHeight)
        for action in PanelSubmenu.core.actions(in: model) {
            let row = ActionRow(
                model: model, action: action, dismiss: {}, openSettings: {}, iconPlacement: .flyoutGutter
            )
            .frame(width: rowSize.width, height: rowSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            let bitmap = try rasterize(row, size: rowSize, appearance: .aqua)
            if action.icon != nil {
                let iconStart = leftmostInk(in: bitmap, height: rowSize.height)
                #expect(abs(iconStart - gutter) <= 1, "\(action): \(iconStart)")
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

    /// A node row is one line and never draws its protocol: its tooltip shows it under the
    /// full name, from the data: its type, and UDP when it relays it. DIRECT has none, so
    /// its tooltip is its name alone.
    @Test func aNodesProtocolShowsInItsTooltip() throws {
        let model = makeModel()
        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: NodeRows.rowHeight)
        func rowInk(caption: String) throws -> Int {
            let row = MemberRow(name: "🇸🇬 【亚洲】新加坡01丨Vless", caption: caption, latency: nil, isSelected: false)
                .frame(width: rowSize.width, height: rowSize.height)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            return inkPixels(
                in: try rasterize(row, size: rowSize, appearance: .aqua), rect: CGRect(origin: .zero, size: rowSize))
        }
        #expect(try rowInk(caption: "Vless · UDP") == rowInk(caption: ""))

        let withUDP = "🇸🇬 【亚洲】新加坡01丨Vless"
        let withoutUDP = "🇸🇬 【亚洲】新加坡02丨Vless"
        #expect(NodeRows.caption(of: withUDP, in: model) == "Vless · UDP")
        #expect(NodeRows.caption(of: withoutUDP, in: model) == "Vless")
        #expect(
            MemberRow.tooltip(name: withUDP, caption: NodeRows.caption(of: withUDP, in: model))
                == withUDP + "\nVless · UDP")
        #expect(MemberRow.tooltip(name: "DIRECT", caption: NodeRows.caption(of: "DIRECT", in: model)) == "DIRECT")
    }

    /// A node's leading bar sits inside the row's highlight, as far from the highlight's
    /// leading edge as from the name after it, and takes no room: the name starts at the
    /// gutter, selected or not.
    @Test func theLeadingBarSitsInsideTheHighlightAndTakesNoRoom() throws {
        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: NodeRows.rowHeight)
        func nodeRow(isSelected: Bool) throws -> NSBitmapImageRep {
            let row = MemberRow(
                name: "🇭🇰【亚洲】香港01丨直连", caption: "", latency: nil, isSelected: isSelected
            )
            .frame(width: rowSize.width, height: rowSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            return try rasterize(row, size: rowSize, appearance: .aqua)
        }
        /// Where the bar starts and ends, and the ink after it starts.
        func barAndNext(in bitmap: NSBitmapImageRep, height: CGFloat) -> (start: CGFloat, end: CGFloat, next: CGFloat) {
            let start = leftmostInk(in: bitmap, height: height)
            let end = rightmostInk(in: bitmap, height: height, before: start + FlyoutSelectionBar.width + 1.5)
            return (start, end, leftmostInk(in: bitmap, height: height, past: end + 0.5))
        }
        let bar = barAndNext(in: try nodeRow(isSelected: true), height: rowSize.height)
        // The room before the bar, inside the highlight, matches the room after it.
        let before = bar.start - PanelMetrics.highlightInset
        let after = bar.next - bar.end
        #expect(before >= 3, "\(bar)")
        #expect(abs(bar.end - bar.start - FlyoutSelectionBar.width) <= 1, "\(bar)")
        #expect(abs(before - after) <= 1.5, "\(bar)")
        let nameStart = bar.next
        #expect(abs(nameStart - leftmostInk(in: try nodeRow(isSelected: false), height: rowSize.height)) <= 0.5)
        #expect(abs(nameStart - PanelMetrics.gutter) <= 2, "\(nameStart)")
    }

    /// A flyout's window stops at the gap on the side facing the main panel, closer than
    /// its shadow reaches; the shadow fades out by that edge, so where the flyout hangs
    /// below the main panel it ends softly, not in a band cut off by the window. Dark mode's
    /// shadow is the stronger one.
    @Test func aFlyoutsShadowFadesOutByTheWindowsEdge() throws {
        let model = makeModel()
        let placement = try scene(model, opening: .subscriptions).placement
        #expect(placement.side == .left)
        #expect(placement.windowInsets.trailing < PanelShadow.reach)
        let size = placement.windowFrame.size
        let bitmap = try rasterize(
            flyoutView(model, .subscriptions, placement), size: size, appearance: .darkAqua)
        func maxAlpha(column x: Int) -> Int {
            (0..<bitmap.pixelsHigh).reduce(0) { most, y in
                var pixel = [Int](repeating: 0, count: 4)
                bitmap.getPixel(&pixel, atX: x, y: y)
                return max(most, pixel[3])
            }
        }
        // The window's edge on the gap side, and for reference just inside it.
        let edge = maxAlpha(column: bitmap.pixelsWide - 1)
        let inside = maxAlpha(column: bitmap.pixelsWide - Int(placement.windowInsets.trailing))
        #expect(inside > 10, "the shadow shows beside the flyout")
        #expect(edge <= 3, "the shadow is cut off by the window's edge: alpha \(edge)")
    }

    /// Every row of the groups' flyout with a delay ends it on one edge, before the
    /// accessory column, whatever the row's kind.
    @Test func theGroupsFlyoutsDelaysEndOnOneEdge() throws {
        let model = makeModel()
        let rowHeight = PanelMetrics.rowHeight
        let size = CGSize(width: PanelMetrics.flyoutWidth, height: CGFloat(model.groups.count) * rowHeight)
        let list = ProxyGroupList(model: model)
            .frame(width: size.width, height: size.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let bitmap = try rasterize(list, size: size, appearance: .aqua)
        let delayEdge = size.width - PanelMetrics.gutter - PanelMetrics.accessoryColumn - PanelMetrics.columnSpacing
        func inkEnd(row: Int) -> CGFloat? {
            var x = Int(delayEdge * 2) + 1
            while x >= 0 {
                let column = CGRect(x: CGFloat(x) / 2, y: CGFloat(row) * rowHeight, width: 0.5, height: rowHeight)
                if inkPixels(in: bitmap, rect: column) > 0 { return CGFloat(x + 1) / 2 }
                x -= 1
            }
            return nil
        }
        // The rows with a delay: groups whose pick has one.
        let delayed = model.groups.indices.filter { GroupSummary(model: model, group: model.groups[$0]).latency != nil }
        #expect(delayed.count >= 4)
        // A relay's total delay and a fixed pick's delay are among them.
        #expect(delayed.contains { model.groups[$0].kind == .relay })
        #expect(delayed.contains { model.groups[$0].pinned != nil })
        for row in delayed {
            let end = try #require(inkEnd(row: row))
            #expect(abs(end - delayEdge) <= 1.5, "row \(row) ends at \(end), the edge is \(delayEdge)")
        }
    }

    /// Every group's type badge sits at the gutter and every name starts one column after
    /// it, whatever the group's kind or state.
    @Test func theGroupsFlyoutStartsBadgesAtTheGutterAndNamesAfterThem() throws {
        let model = makeModel()
        // A pick, a fixed pick, and no pick.
        let picked = try #require(model.groups.first)
        let fixed = try #require(model.group(named: PrototypeData.pinnedGroupName))
        let balanced = try #require(model.groups.first { $0.kind == .loadBalance })
        let nameColumn = PanelMetrics.gutter + GroupTypeBadgeView.size + PanelMetrics.columnSpacing
        for group in [picked, fixed, balanced] {
            let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.rowHeight)
            let row = groupRow(model, group)
                .frame(width: rowSize.width, height: rowSize.height)
                .background(PanelColor.solidBase)
                .environment(\.colorScheme, .light)
            let bitmap = try rasterize(row, size: rowSize, appearance: .aqua)
            let badgeStart = leftmostInk(in: bitmap, height: rowSize.height)
            #expect(abs(badgeStart - PanelMetrics.gutter) <= 1.5, "\(group.name): badge at \(badgeStart)")
            let nameStart = leftmostInk(
                in: bitmap, height: rowSize.height, past: PanelMetrics.gutter + GroupTypeBadgeView.size + 1)
            #expect(abs(nameStart - nameColumn) <= 3, "\(group.name): name at \(nameStart), column \(nameColumn)")
        }
    }

    /// A fixed url-test group's badge is drawn inverted, a normal group's is not: the
    /// inverted square is dark (label-coloured), the grey-filled one stays light.
    @Test func onlyAFixedGroupsBadgeIsInverted() throws {
        let model = makeModel()
        let fixed = try #require(model.group(named: PrototypeData.pinnedGroupName))
        let normal = try #require(model.group(named: PrototypeData.mainGroupName))
        #expect(GroupSummary(model: model, group: fixed).isFixed)
        #expect(!GroupSummary(model: model, group: normal).isFixed)
        let size = CGSize(width: GroupTypeBadgeView.size, height: GroupTypeBadgeView.size)
        func brightness(_ group: ProxyGroup) throws -> Double {
            let summary = GroupSummary(model: model, group: group)
            let badge = GroupTypeBadgeView(kind: summary.kind, isFixed: summary.isFixed)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let bitmap = try rasterize(badge, size: size, appearance: .aqua)
            let data = try #require(bitmap.bitmapData)
            var total = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    total += Int(data[y * bitmap.bytesPerRow + x * 4 + 1])
                }
            }
            return Double(total) / Double(bitmap.pixelsHigh * bitmap.pixelsWide)
        }
        let fixedBrightness = try brightness(fixed)
        let normalBrightness = try brightness(normal)
        #expect(fixedBrightness < 100, "inverted badge brightness \(fixedBrightness)")
        #expect(normalBrightness > 180, "normal badge brightness \(normalBrightness)")
    }

    /// When a long name and a long pick both overflow, the pick gives way first but keeps
    /// about `GroupRow.stateFloor` before the delay; the name takes the rest from the gutter.
    @Test func aGroupRowsPickGivesWayFirstDownToItsFloor() throws {
        let model = makeModel()
        // A relay's path is worked out from its members, so the group needs no place in
        // the model; both hops have delays, so the delay column shows.
        let group = ProxyGroup(
            name: String(repeating: "很长的名字", count: 8), kind: .relay,
            members: ["🇭🇰【亚洲】香港03丨IEPL【1.5x】", "🇺🇸【北美洲】美国01原生丨直连【2x】"], selected: nil)
        #expect(GroupSummary(model: model, group: group).latency != nil)
        let rowSize = CGSize(width: PanelMetrics.flyoutWidth, height: PanelMetrics.rowHeight)
        let row = groupRow(model, group)
            .frame(width: rowSize.width, height: rowSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let bitmap = try rasterize(row, size: rowSize, appearance: .aqua)
        let delayStart =
            rowSize.width - PanelMetrics.gutter - PanelMetrics.accessoryColumn - PanelMetrics.columnSpacing
            - PanelMetrics.latencyColumn
        // The pick's stub: ink all along the floor's span before the delay column.
        let floorStart = delayStart - PanelMetrics.columnSpacing - GroupRow.stateFloor
        for x in stride(from: floorStart + 4, to: delayStart - PanelMetrics.columnSpacing - 4, by: 12) {
            let band = CGRect(x: x, y: 0, width: 8, height: rowSize.height)
            #expect(inkPixels(in: bitmap, rect: band) > 0, "no pick ink at \(x)")
        }
        // The name still fills from the gutter to near the pick.
        let nameBand = CGRect(x: floorStart - 40, y: 0, width: 20, height: rowSize.height)
        #expect(inkPixels(in: bitmap, rect: nameBand) > 0)
    }

    // MARK: Flyout

    /// 代理组's flyout at its first level, one line per group: the name, then the state.
    /// Selectors on a node (with its delay), following another group, and on DIRECT and
    /// REJECT; url-test automatic and fixed (its badge inverted); fallback; load-balance
    /// with no state; relay with its path and total delay.
    @Test(arguments: Theme.allCases)
    func flyoutGroups(_ theme: Theme) throws {
        let model = makeModel()
        // Every row shows, none scrolled out of the render.
        #expect(
            DetailList.height(of: .groups, in: model, cappedAt: TestScreen.thirteenInch.cap)
                == DetailList.height(of: .groups, in: model))
        try renderFlyout(model, opening: .groups, theme, name: "flyout-groups-\(theme.rawValue)")
    }

    /// A group with fewer nodes than the search threshold: no search field; the count
    /// follows the type in the navigation bar.
    @Test(arguments: Theme.allCases)
    func flyoutGroupWithoutSearch(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("🔯 故障转移"), theme, name: "flyout-group-no-search-\(theme.rawValue)")
    }

    /// The AI group's nodes pushed over the groups, scrolled to its pick (checked, no
    /// background), at the 13" cap: the navigation bar, then the search field; 节点选择
    /// above the divider, then the nodes. The window keeps
    /// the room below for the taller of the two levels.
    @Test(arguments: Theme.allCases)
    func flyoutGroup(_ theme: Theme) throws {
        try renderFlyout(makeModel(), opening: .group("🤖 AI 服务"), theme, name: "flyout-group-\(theme.rawValue)")
    }

    /// The pointer on a node: the row shows its test button. Its protocol is in its
    /// tooltip, which a render does not show.
    @Test(arguments: Theme.allCases)
    func flyoutGroupHoveredProtocol(_ theme: Theme) throws {
        try renderFlyout(
            makeModel(), opening: .group("🤖 AI 服务"), hovering: "🇺🇸【北美洲】美国01原生丨直连【2x】", theme,
            name: "flyout-group-hovered-protocol-\(theme.rawValue)")
    }

    /// Delay colours on delays across the bands: 40, 120, 200, 350, 700 ms and a timeout,
    /// then an untested row.
    @Test(arguments: Theme.allCases)
    func delayColors(_ theme: Theme) throws {
        let size = CGSize(width: PanelMetrics.flyoutWidth, height: NodeRows.rowHeight)
        let delays: [Latency?] = [
            .milliseconds(40), .milliseconds(120), .milliseconds(200), .milliseconds(350), .milliseconds(700),
            .timeout, nil,
        ]
        let view = VStack(spacing: 0) {
            ForEach(delays.indices, id: \.self) { index in
                MemberRow(
                    name: "🇭🇰【亚洲】香港0\(index + 1)", caption: "Vless",
                    latency: delays[index], isSelected: index == 0
                )
                .frame(width: size.width, height: size.height)
            }
        }
        .padding(.vertical, DetailList.topPadding)
        .frame(width: PanelMetrics.flyoutWidth)
        .panelChrome(material: .gradient, systemMaterial: .menu, isDark: theme == .dark)
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: "delay-colors-\(theme.rawValue)")
    }

    // MARK: Node flyout

    /// The main group's nodes in the subscription's order, under the navigation bar and the
    /// search field; no footer.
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

    /// url-test with a node fixed: it is the checked row, and the nav bar's pin (恢复自动)
    /// leads its actions, the dim part reading only "URLTest".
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

    /// 全局's flyout alone: every node.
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
        .panelChrome(material: .gradient, systemMaterial: .menu, isDark: theme == .dark)
        .padding(EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(view, appearance: theme.appearance, function: "subscription-flyout-row-states-\(theme.rawValue)")
    }

    /// The current subscription's check: current with usage, current with no usage info,
    /// current under the pointer (the ↻ replaces the check), current while updating, and a
    /// plain row.
    @Test(arguments: Theme.allCases)
    func subscriptionSelection(_ theme: Theme) throws {
        let model = makeModel()
        let usage = Subscription.Usage(
            usedGigabytes: 38.2, totalGigabytes: 200, expiresAt: .seconds(28 * 86_400), expiryDate: "12-31")
        func entry(
            _ name: String, usage: Subscription.Usage?, isCurrent: Bool = true,
            isUpdating: Bool = false, hovered: Bool = false
        ) -> SubscriptionEntry {
            SubscriptionEntry(
                subscription: Subscription(name: name, updatedAt: .seconds(-180), failure: nil, usage: usage),
                isCurrent: isCurrent, isUpdating: isUpdating,
                ago: SubscriptionText.Ago(.seconds(180)), isHoveredOverride: hovered,
                actions: SubscriptionEntryActions(model: model))
        }
        let entries = [
            entry("机场 A", usage: usage),
            entry("朋友分享", usage: nil),
            entry("机场 A · hovered", usage: usage, hovered: true),
            entry("Nebula Cloud · updating", usage: usage, isUpdating: true),
            entry("机场 B", usage: usage, isCurrent: false),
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
        .panelChrome(material: .gradient, systemMaterial: .menu, isDark: theme == .dark)
        .padding(EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right))
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        try render(
            view, appearance: theme.appearance,
            function: "subscription-selection-\(theme.rawValue)")
    }

    /// The panel and the AI group's flyout as they sit on a 13" screen, the flyout's
    /// search field level with the open row: on the right where it fits, and on the left
    /// for a panel near the screen's right edge.
    @Test(arguments: Theme.allCases)
    func onScreenGroup(_ theme: Theme) throws {
        for spot in [PanelSpot.roomOnTheRight, .nearTheRightEdge] {
            let model = makeModel()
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

    /// The large provider: Netflix's 42 members pushed in the groups' flyout at the cap.
    @Test(arguments: Theme.allCases)
    func manyGroupsOnScreen(_ theme: Theme) throws {
        let model = makeModel()
        model.scenario = .manyGroups
        try renderOnScreen(
            model, opening: .group("🎬 Netflix"), theme, name: "many-onscreen-group-\(theme.rawValue)")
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
        .panelChrome(material: .gradient, systemMaterial: .menu, isDark: theme == .dark)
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

    /// 节点's flyout beside its row: the search field first, then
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
        name: String
    ) throws {
        let height = HeightProbe()
        func view() -> MenuBarView {
            MenuBarView(
                model: model, maxHeight: maxHeight, partFramesChanged: nil,
                panelHeightChanged: { height.value = $0 }, dismiss: {}, openMainWindow: { _ in },
                presentSettings: { _ in })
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
            function: name
        )
    }

    private struct Scene {
        let mainWindow: NSRect
        let placement: FlyoutPlacement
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
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, at spot: PanelSpot = .nearTheRightEdge
    ) throws -> Scene {
        let screen = TestScreen.thirteenInch
        let scroll = MiddleScrollState()
        let panel = PanelHarness(model: model, maxHeight: screen.cap, scroll: scroll)
        let height = try #require(panel.reports.last)
        if case .menu(let submenu) = detail {
            let bottomMenu = try #require(panel.parts[.bottomMenu])
            model.toggleDetail(detail, anchor: bottomMenu.minY + BottomMenu.rowOffset(of: submenu))
        } else {
            // A group's nodes open as a click on 代理组, then on the group's row, would.
            model.toggleDetail(detail.flyout, anchor: scroll.anchor(for: detail.flyout))
            if case .group(let name) = detail { model.showGroup(name) }
        }
        let insets = PanelMetrics.shadowInsets
        let width = PanelMetrics.width
        let main = NSRect(
            x: screen.visibleFrame.maxX - PanelMetrics.screenMargin - width - spot.gapToTheRightEdge,
            y: screen.panelTop - height,
            width: width, height: height)
        let placement = FlyoutPlacement(
            mainPanelFrame: main, rowTop: main.maxY - model.detailAnchor,
            contentHeight: FlyoutPlacement.contentHeight(of: detail.flyout, in: model, cappedAt: screen.cap),
            roomHeight: FlyoutPlacement.roomHeight(of: detail, in: model, cappedAt: screen.cap),
            maxHeight: screen.cap,
            visibleFrame: screen.visibleFrame)
        let mainWindow = NSRect(
            x: main.minX - insets.left, y: main.minY - insets.bottom, width: width + insets.left + insets.right,
            height: height + insets.top + insets.bottom)
        #expect(placement.side == (spot == .roomOnTheRight ? .right : .left))
        return Scene(mainWindow: mainWindow, placement: placement)
    }

    private func flyoutView(
        _ model: MenuBarModel, _ detail: MenuBarModel.Detail, _ placement: FlyoutPlacement, hovering: String? = nil
    )
        -> FlyoutView
    {
        FlyoutView(
            model: model, detail: detail, placement: placement, presentation: FlyoutPresentation(isShown: true),
            hoveredEntryID: hovering, heightChanged: { _ in }, dismiss: {}, presentSettings: { _ in })
    }

    /// The flyout alone, its whole window: a search leaves transparent room below it.
    private func renderFlyout(
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, query: String = "", hovering: String? = nil,
        _ theme: Theme, name: String
    ) throws {
        let scene = try scene(model, opening: detail)
        model.memberQuery = query
        try render(
            flyoutView(model, detail, scene.placement, hovering: hovering), size: scene.placement.windowFrame.size,
            appearance: theme.appearance, inWindow: query.isEmpty, function: name)
    }

    /// The panel and its flyout side by side, cropped to the two windows.
    private func renderOnScreen(
        _ model: MenuBarModel, opening detail: MenuBarModel.Detail, at spot: PanelSpot = .nearTheRightEdge,
        hovering: String? = nil, _ theme: Theme, name: String
    ) throws {
        let scene = try scene(model, opening: detail, at: spot)
        let flyoutWindow = scene.placement.windowFrame
        let canvas = scene.mainWindow.union(flyoutWindow)
        let view = ZStack(alignment: .topLeading) {
            MenuBarView(
                model: model, maxHeight: TestScreen.thirteenInch.cap, partFramesChanged: nil,
                panelHeightChanged: { _ in }, dismiss: {}, openMainWindow: { _ in }, presentSettings: { _ in }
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
            MenuBarView(
                model: model, maxHeight: 264, panelHeightChanged: { _ in }, dismiss: {}, openMainWindow: { _ in },
                presentSettings: { _ in }),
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
            HeroView(model: model, openSettings: {}, openMainWindow: {}, mapFrameOverride: frame)
            ControlsSection(model: model)
        }
        .frame(width: PanelMetrics.width)
        .panelChrome(material: model.material, systemMaterial: model.systemMaterial, isDark: isDark)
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

    private func groupRow(_ model: MenuBarModel, _ group: ProxyGroup) -> GroupRow {
        GroupRow(summary: GroupSummary(model: model, group: group), actions: GroupRowActions(model: model))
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

    /// The rightmost ink column of `height` points left of `endX` (the whole width when
    /// nil), in points (its right edge); -1 when the band holds no ink.
    private func rightmostInk(in bitmap: NSBitmapImageRep, height: CGFloat, before endX: CGFloat? = nil) -> CGFloat {
        var x = endX.map { min(Int($0 * 2), bitmap.pixelsWide) - 1 } ?? bitmap.pixelsWide - 1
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
