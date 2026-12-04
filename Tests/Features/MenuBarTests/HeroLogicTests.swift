import CoreGraphics
import Foundation
import Platform
import Testing

@testable import MenuBarFeature

/// Pure logic behind the hero: per-exit traffic shares, probe majority & mismatch flags,
/// and map framing.
@MainActor
struct HeroLogicTests {
    // MARK: ExitTraffic

    @Test func firstSnapshotSetsBaselineWithoutReportingOldBytes() {
        var traffic = ExitTraffic(window: 3, idleAfter: 2, quietBelow: 100)
        traffic.ingest(
            [MihomoConnection(id: "c1", chains: ["HK-01", "节点选择"], upload: 50_000, download: 900_000)],
            elapsed: .seconds(1)
        )
        #expect(traffic.current == .zero)
        #expect(traffic.connectionCount == 1)
        #expect(traffic.exits().isEmpty)
    }

    @Test func byteDeltasSumPerExitIncludeDirectAndExcludeReject() throws {
        var traffic = ExitTraffic(window: 3, idleAfter: 2, quietBelow: 100)
        traffic.ingest(
            [
                MihomoConnection(id: "hk", chains: ["HK-01", "节点选择"], upload: 1_000, download: 10_000),
                MihomoConnection(id: "us", chains: ["US-01", "🤖 AI 服务"], upload: 500, download: 5_000),
                MihomoConnection(id: "dir", chains: [ExitTraffic.direct, "🍎 Apple"], upload: 0, download: 2_000),
                MihomoConnection(id: "ad1", chains: ["REJECT", "🛑 广告"], upload: 9_000, download: 90_000),
                MihomoConnection(id: "ad2", chains: ["REJECT-DROP", "🛑 广告"], upload: 9_000, download: 90_000),
            ],
            elapsed: .seconds(1)
        )
        // Next second: HK moves 6800, US moves 2200 (plus a new connection of 0 -> 0),
        // DIRECT moves 1000, REJECT moves 50000 (ignored).
        traffic.ingest(
            [
                MihomoConnection(id: "hk", chains: ["HK-01", "节点选择"], upload: 1_800, download: 16_000),
                MihomoConnection(id: "us", chains: ["US-01", "🤖 AI 服务"], upload: 700, download: 7_000),
                MihomoConnection(id: "dir", chains: [ExitTraffic.direct, "🍎 Apple"], upload: 100, download: 2_900),
                MihomoConnection(id: "ad1", chains: ["REJECT", "🛑 广告"], upload: 19_000, download: 130_000),
            ],
            elapsed: .seconds(1)
        )
        #expect(traffic.connectionCount == 4)
        #expect(traffic.current == TrafficSample(upload: 1_100, download: 8_900))
        let exits = traffic.exits()
        try #require(exits.count == 3)
        #expect(exits[0].name == "HK-01")
        #expect(abs(exits[0].share - 0.68) < 0.001)
        #expect(exits[1].name == "US-01")
        #expect(abs(exits[1].share - 0.22) < 0.001)
        #expect(exits[2].isDirect)
        #expect(abs(exits[2].share - 0.10) < 0.001)
    }

    @Test func newAndReusedConnectionIDsCountTheirFreshBytes() throws {
        var traffic = ExitTraffic(window: 2, idleAfter: 3, quietBelow: 100)
        traffic.ingest(
            [MihomoConnection(id: "reused", chains: ["HK-01"], upload: 10_000, download: 50_000)],
            elapsed: .seconds(1)
        )
        // `reused` dropped below its old counter (a new connection under the same id),
        // and `fresh` was not in the baseline at all.
        traffic.ingest(
            [
                MihomoConnection(id: "reused", chains: ["HK-01"], upload: 200, download: 800),
                MihomoConnection(id: "fresh", chains: ["JP-01"], upload: 0, download: 1_000),
            ],
            elapsed: .seconds(1)
        )
        let exits = traffic.exits()
        try #require(exits.count == 2)
        #expect(exits.allSatisfy { abs($0.share - 0.5) < 0.001 })
    }

    @Test func dialerMapResolvesRelayHopsAndStopsOnCycles() throws {
        var traffic = ExitTraffic()
        traffic.ingest([MihomoConnection(id: "c", chains: ["我的 VPS"], upload: 0, download: 0)], elapsed: .seconds(1))
        traffic.ingest(
            [MihomoConnection(id: "c", chains: ["我的 VPS"], upload: 1_000, download: 9_000)],
            elapsed: .seconds(1)
        )
        let chain = try #require(traffic.exits(dialers: ["我的 VPS": "HK-01", "HK-01": "Entry"]).first)
        #expect(chain.via == ["Entry", "HK-01"])

        let cyclic = try #require(traffic.exits(dialers: ["我的 VPS": "HK-01", "HK-01": "我的 VPS"]).first)
        #expect(cyclic.via == ["HK-01"])
    }

    @Test func quietSnapshotsEnterIdleAndBusySnapshotWakesUp() {
        var traffic = ExitTraffic(window: 3, idleAfter: 3, quietBelow: 512)
        let conn = { (bytes: Int64) in [MihomoConnection(id: "k", chains: ["HK-01"], upload: 0, download: bytes)] }
        traffic.ingest(conn(1_000), elapsed: .seconds(1))
        traffic.ingest(conn(1_100), elapsed: .seconds(1))
        traffic.ingest(conn(1_200), elapsed: .seconds(1))
        #expect(!traffic.isIdle)
        traffic.ingest(conn(1_250), elapsed: .seconds(1))
        #expect(traffic.isIdle)
        traffic.ingest(conn(10_000), elapsed: .seconds(1))
        #expect(!traffic.isIdle)
    }

    // MARK: ExitLocation & TraceResult

    @Test func traceBodyParsesValidResponseAndRejectsIncompleteInput() throws {
        let trace = try #require(
            TraceResult(body: "fl=21f\nip=203.0.113.9\nts=1\nloc=hk\ncolo=hkg\nwarp=plus\n")
        )
        #expect(trace == TraceResult(ip: "203.0.113.9", loc: "HK", colo: "HKG", warp: true))
        #expect(TraceResult(body: "ip=203.0.113.9\nloc=HK\n") == nil)
        #expect(TraceResult(body: "not a trace page") == nil)
    }

    @Test func exitLocationPicksMajorityColoAndFlagsMismatchesAndBalancing() throws {
        // Majority SIN (2 vs 1), and two servers seen -> hasSeveralExits.
        let balanced = ExitLocation.resolve(
            nodeName: "🇸🇬【亚洲】新加坡03丨直连",
            attempts: [
                .trace(TraceResult(ip: "203.0.113.90", loc: "SG", colo: "SIN")),
                .trace(TraceResult(ip: "203.0.113.120", loc: "SG", colo: "HKG")),
                .trace(TraceResult(ip: "203.0.113.91", loc: "SG", colo: "SIN")),
            ]
        )
        guard case .measured(let sg) = balanced else {
            Issue.record("expected measured exit")
            return
        }
        #expect(sg.colo == "SIN")
        #expect(sg.hasSeveralExits)
        #expect(!sg.ipAndColoDiffer)
        #expect(!sg.contradictsName)

        // US IP reaching Cloudflare in Singapore -> ipAndColoDiffer.
        let crossCountry = ExitLocation.resolve(
            nodeName: "🇺🇸【北美洲】美国01原生丨直连【2x】",
            attempts: Array(repeating: .trace(TraceResult(ip: "198.51.100.7", loc: "US", colo: "SIN")), count: 3)
        )
        guard case .measured(let usSin) = crossCountry else {
            Issue.record("expected measured exit")
            return
        }
        #expect(usSin.ipAndColoDiffer)
        #expect(!usSin.contradictsName)
        #expect(usSin.point == Places.airport("SIN"))

        // Named Korea, measured in Japan -> contradictsName, measurement wins.
        let misnamed = ExitLocation.resolve(
            nodeName: "🇰🇷【亚洲】韩国02丨直连",
            attempts: Array(repeating: .trace(TraceResult(ip: "192.0.2.44", loc: "JP", colo: "NRT")), count: 3)
        )
        guard case .measured(let jp) = misnamed else {
            Issue.record("expected measured exit")
            return
        }
        #expect(jp.contradictsName)
        #expect(!jp.ipAndColoDiffer)
        #expect(jp.ipCountry == "JP")
        #expect(jp.point == Places.airport("NRT"))
    }

    @Test func failedOrMissingProbesFallBackToNameGuess() {
        let failed = ExitLocation.resolve(nodeName: "🇯🇵【亚洲】日本01丨直连", attempts: [.failed, .failed])
        #expect(failed.isApproximate)
        #expect(failed.point == Places.country("JP"))
        if case .approximate(let approx) = failed {
            #expect(approx.reason == .failed)
            #expect(approx.guess?.country == "JP")
        }

        let unprobed = ExitLocation.resolve(nodeName: "🇺🇸【北美洲】洛杉矶03丨Vless", attempts: [])
        if case .approximate(let approx) = unprobed {
            #expect(approx.reason == .notProbed)
            #expect(approx.guess?.airport == "LAX")
        }

        let unknown = ExitLocation.resolve(nodeName: "Node 01", attempts: [.failed])
        #expect(unknown.point == nil)
    }

    // MARK: MapFrame

    @Test func mapFrameFitsEveryPointRespectsMinimumSpanAndAspectRange() {
        let plot = CGRect(
            x: 0, y: PanelMetrics.heroPlotTop, width: 360, height: PanelMetrics.heroHeight - PanelMetrics.heroPlotTop)
        let padding = CGSize(width: 44, height: 11)
        let inset = plot.insetBy(dx: padding.width, dy: padding.height).insetBy(dx: -0.5, dy: -0.5)

        // Short hop: Shanghai -> Hong Kong (~7.5° longitude) expands to >= 20° span.
        let shanghai = GeoPoint(longitude: 121.47, latitude: 31.23)
        let hongKong = GeoPoint(longitude: 113.91, latitude: 22.31)
        let shortFrame = MapFrame.fitting([shanghai, hongKong], in: plot, padding: padding)
        let spanX = shortFrame.degreesPerPointX * Double(plot.width - padding.width * 2)
        #expect(spanX >= MapFrame.minimumLongitudeSpan - 0.001)
        #expect(MapFrame.aspectRange.contains(shortFrame.aspect))
        #expect(inset.contains(shortFrame.point(shanghai, plot: plot)))
        #expect(inset.contains(shortFrame.point(hongKong, plot: plot)))

        // Tall north–south hop: Tokyo -> Sydney widens X to stay <= aspectRange.upperBound.
        let tokyo = GeoPoint(longitude: 139.69, latitude: 35.69)
        let sydney = GeoPoint(longitude: 151.18, latitude: -33.95)
        let tallFrame = MapFrame.fitting([tokyo, sydney], in: plot, padding: padding)
        #expect(tallFrame.aspect <= MapFrame.aspectRange.upperBound + 0.0001)
        #expect(tallFrame.aspect >= MapFrame.aspectRange.lowerBound - 0.0001)
        #expect(inset.contains(tallFrame.point(tokyo, plot: plot)))
        #expect(inset.contains(tallFrame.point(sydney, plot: plot)))

        // Pacific crossing: Shanghai (121.47°) -> San Jose (-121.93°) unwraps across the
        // Pacific rather than spanning 243° the wrong way round.
        let sanJose = GeoPoint(longitude: -121.93, latitude: 37.36)
        let pacificFrame = MapFrame.fitting([shanghai, hongKong, sanJose], in: plot, padding: padding)
        #expect(pacificFrame.point(shanghai, plot: plot).x < pacificFrame.point(sanJose, plot: plot).x)
        for point in [shanghai, hongKong, sanJose] {
            let screen = pacificFrame.point(point, plot: plot)
            #expect(inset.contains(screen))
            let roundTrip = pacificFrame.coordinate(at: screen, plot: plot)
            #expect(abs(roundTrip.latitude - point.latitude) < 0.01)
        }
    }
}
