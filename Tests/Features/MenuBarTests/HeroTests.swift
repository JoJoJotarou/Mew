import DesignSystem
import Foundation
import Mihomo
import Platform
import Profiles
import Runtime
import Testing

@testable import MenuBarFeature

@MainActor
struct HeroTests {
    private let en = Locale(identifier: "en")
    private let zhHans = Locale(identifier: "zh-Hans")

    // MARK: - ExitPlaceInference

    @Test func infersPlacesFromFlagsCitiesRegionsAndDirect() {
        let hk = ExitPlaceInference.infer(from: "🇭🇰 香港 01", locale: en)
        #expect(hk.displayName == "Hong Kong")
        #expect(hk.regionCode == "HK")
        #expect(hk.isInferred)
        #expect(!hk.isDirect)
        #expect(hk.coordinate != nil)

        let hkZh = ExitPlaceInference.infer(from: "🇭🇰 香港 01", locale: zhHans)
        #expect(hkZh.displayName == "香港")

        let tokyo = ExitPlaceInference.infer(from: "Tokyo-02", locale: en)
        #expect(tokyo.displayName == "Tokyo")
        #expect(tokyo.regionCode == "JP")
        #expect(tokyo.isInferred)

        let sg = ExitPlaceInference.infer(from: "SG-IPLC", locale: en)
        #expect(sg.displayName == "Singapore")
        #expect(sg.regionCode == "SG")
        #expect(sg.isInferred)

        let usWest = ExitPlaceInference.infer(from: "US West", locale: en)
        #expect(usWest.displayName == "United States")
        #expect(usWest.regionCode == "US")
        #expect(usWest.isInferred)
        #expect(usWest.coordinate == GeoCoordinate(longitude: -122.42, latitude: 37.77))

        let flagJP = ExitPlaceInference.infer(from: "🇯🇵 Node 03", locale: en)
        #expect(flagJP.displayName == "Japan")
        #expect(flagJP.regionCode == "JP")
        #expect(flagJP.isInferred)

        let direct = ExitPlaceInference.infer(from: "DIRECT", locale: en)
        #expect(direct.isDirect)
        #expect(!direct.isInferred)
        #expect(direct.coordinate == nil)
    }

    @Test func unknownNodeNameFallsBackVerbatimWithoutGuessing() {
        let dead = ExitPlaceInference.infer(from: "Dead-01", locale: en)
        #expect(dead.displayName == "Dead-01")
        #expect(!dead.isInferred)
        #expect(dead.coordinate == nil)

        let fresh = ExitPlaceInference.infer(from: "Fresh-01", locale: en)
        #expect(fresh.displayName == "Fresh-01")
        #expect(!fresh.isInferred)
        #expect(fresh.coordinate == nil)

        let custom = ExitPlaceInference.infer(from: "Custom Relay", locale: en)
        #expect(custom.displayName == "Custom Relay")
        #expect(!custom.isInferred)
    }

    @Test func approximateHomeCoordinateResolvesKnownAndFallbackTimeZones() throws {
        let shanghai = try #require(TimeZone(identifier: "Asia/Shanghai"))
        #expect(
            ExitPlaceInference.approximateHomeCoordinate(timeZone: shanghai)
                == GeoCoordinate(longitude: 121.47, latitude: 31.23))

        let gmtPlus8 = try #require(TimeZone(secondsFromGMT: 8 * 3_600))
        let fallback = ExitPlaceInference.approximateHomeCoordinate(timeZone: gmtPlus8)
        #expect(abs(fallback.longitude - 120.0) < 0.001)
    }

    // MARK: - HeroHeadline

    @Test func resolvesStoppedStartingAndPortInUseAlerts() {
        let stopped = MenuBarModel(coreState: { .stopped })
        #expect(
            HeroHeadline.resolve(for: stopped, locale: en)
                == .alert(
                    title: "Core stopped",
                    detail: "Start or inspect the core in Settings."
                ))

        let portInUse = MenuBarModel(coreState: { .failed(.process(.portInUse(port: 7890, use: .mixed))) })
        #expect(
            HeroHeadline.resolve(for: portInUse, locale: en)
                == .alert(
                    title: "Port 7890 is in use",
                    detail: "Quit the app using the port, or change it in Settings."
                ))

        let genericFailure = MenuBarModel(coreState: { .failed(.process(.launchFailed("permission denied"))) })
        #expect(
            HeroHeadline.resolve(for: genericFailure, locale: en)
                == .alert(
                    title: "Core failed to start",
                    detail: "Check ports and logs in Settings."
                ))

        let starting = MenuBarModel(coreState: {
            .starting(
                profile: .subscription(id: "s1", name: "Tokyo Sub"), ports: CorePorts(mixed: 7890, controller: 9090))
        })
        #expect(HeroHeadline.resolve(for: starting, locale: en) == .starting(title: "Starting…", subtitle: "Tokyo Sub"))
    }

    @Test func resolvesRunningHeadlinesAcrossRuleGlobalDirectAndIdleStandby() async throws {
        let snapshot = ProxySnapshot(proxies: [
            "GLOBAL": ProxyNode(
                name: "GLOBAL", type: "Selector", history: [], now: "Tokyo-02", all: ["Proxy", "Tokyo-02", "DIRECT"],
                fixed: nil),
            "Proxy": ProxyNode(
                name: "Proxy", type: "Selector", history: [], now: "HK-01", all: ["HK-01", "US West", "DIRECT"],
                fixed: nil),
            "HK-01": ProxyNode(name: "HK-01", type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil),
            "HK-02": ProxyNode(name: "HK-02", type: "Shadowsocks", history: [], now: nil, all: nil, fixed: nil),
            "US West": ProxyNode(name: "US West", type: "Trojan", history: [], now: nil, all: nil, fixed: nil),
            "DIRECT": ProxyNode(name: "DIRECT", type: "Direct", history: [], now: nil, all: nil, fixed: nil),
        ])
        let streams = MockMihomoStreams()
        let session = CoreSession(clock: MockClock())
        session.attach(client: MockMihomoClient(proxies: snapshot), streams: streams)
        while session.proxies == nil {
            await Task.yield()
        }

        let store = MockTrafficLedgerStore()
        let fixedDate = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let ledger = TrafficLedger(store: store, now: { fixedDate })
        ledger.start()
        ledger.ingest(TrafficSample(up: 0, down: 0, upTotal: 0, downTotal: 0))
        ledger.ingest(TrafficSample(up: 120_000, down: 1_200_000, upTotal: 120_000_000, downTotal: 2_400_000_000))

        @MainActor final class ModeBox {
            var mode: ProxyMode = .rule
        }
        let modeBox = ModeBox()
        let model = MenuBarModel(
            session: session,
            trafficLedger: ledger,
            coreState: {
                .running(
                    CoreRunningInfo(
                        profile: .subscription(id: "s1", name: "Sub"),
                        ports: CorePorts(mixed: 7890, controller: 9090),
                        mode: modeBox.mode,
                        overrides: []
                    ))
            }
        )
        model.panelDidOpen()
        while streams.activeConnectionsCount == 0 {
            await Task.yield()
        }

        // Idle standby in Rule mode shows main group's leaf pick ("HK-01" -> "Hong Kong").
        let idleRule = HeroHeadline.resolve(for: model, locale: en)
        guard case .running(let idleRunning) = idleRule else {
            Issue.record("Expected .running")
            return
        }
        #expect(idleRunning.title == "Hong Kong")
        #expect(idleRunning.subtitle == "Guessed from node name")
        #expect(idleRunning.todayUpload == "114 MB")
        #expect(idleRunning.todayDownload == "2.2 GB")

        // Feed active connections across HK-01 + HK-02 (merged into Hong Kong), US West, and DIRECT.
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 0,
                uploadTotal: 0,
                memory: 1_000,
                connections: [
                    makeConnection(id: "c1", chains: ["HK-01", "Proxy"], upload: 0, download: 0),
                    makeConnection(id: "c2", chains: ["HK-02", "Proxy"], upload: 0, download: 0),
                    makeConnection(id: "c3", chains: ["US West", "Proxy"], upload: 0, download: 0),
                    makeConnection(id: "c4", chains: ["DIRECT"], upload: 0, download: 0),
                ]
            ))
        streams.sendConnections(
            ConnectionSnapshot(
                downloadTotal: 1_000_000,
                uploadTotal: 100_000,
                memory: 1_000,
                connections: [
                    makeConnection(id: "c1", chains: ["HK-01", "Proxy"], upload: 50_000, download: 450_000),
                    makeConnection(id: "c2", chains: ["HK-02", "Proxy"], upload: 20_000, download: 200_000),
                    makeConnection(id: "c3", chains: ["US West", "Proxy"], upload: 20_000, download: 200_000),
                    makeConnection(id: "c4", chains: ["DIRECT"], upload: 10_000, download: 100_000),
                ]
            ))
        while session.exitShares.isEmpty {
            await Task.yield()
        }

        let activeRule = HeroHeadline.resolve(for: model, locale: en)
        guard case .running(let activeRunning) = activeRule else {
            Issue.record("Expected .running")
            return
        }
        #expect(activeRunning.title == "Hong Kong")
        #expect(activeRunning.subtitle == "Guessed · United States · Direct")
        #expect(activeRunning.tooltip?.contains("Guessed from node name") == true)
        // Visible subtitle omits percentages; tooltip carries them.
        #expect(!activeRunning.subtitle.contains("%"))
        #expect(activeRunning.tooltip?.contains("%") == true)

        // Direct mode ignores proxy exits and shows Direct.
        modeBox.mode = .direct
        let directHeadline = HeroHeadline.resolve(for: model, locale: en)
        guard case .running(let directRunning) = directHeadline else {
            Issue.record("Expected .running")
            return
        }
        #expect(directRunning.title == "Direct")
        #expect(directRunning.subtitle == "Traffic goes direct")

        // Global mode shows GLOBAL pick ("Tokyo-02" -> "Tokyo") when idle.
        modeBox.mode = .global
        for _ in 0..<3 {
            streams.sendConnections(
                ConnectionSnapshot(downloadTotal: 1_000_000, uploadTotal: 100_000, memory: 1_000, connections: []))
            await Task.yield()
        }
        while !session.isTrafficIdle {
            await Task.yield()
        }
        let globalHeadline = HeroHeadline.resolve(for: model, locale: en)
        guard case .running(let globalRunning) = globalHeadline else {
            Issue.record("Expected .running")
            return
        }
        #expect(globalRunning.title == "Tokyo")
        #expect(globalRunning.subtitle == "Guessed from node name")

        model.panelDidClose()
        session.detach()
    }

    @Test func bundledNaturalEarthWorldMapClassifiesLandAndSeaAccurately() {
        #expect(WorldMap.isLoaded)
        // Major cities / landmasses (including Pacific-unwrapped longitudes > 180°).
        #expect(WorldMap.isLand(GeoCoordinate(longitude: 114.17, latitude: 22.32)))  // Hong Kong
        #expect(WorldMap.isLand(GeoCoordinate(longitude: 139.69, latitude: 35.69)))  // Tokyo
        #expect(WorldMap.isLand(GeoCoordinate(longitude: -0.13, latitude: 51.51)))  // London
        #expect(WorldMap.isLand(GeoCoordinate(longitude: -118.24, latitude: 34.05)))  // Los Angeles
        #expect(WorldMap.isLand(GeoCoordinate(longitude: 241.76, latitude: 34.05)))  // LA wrapped +360°
        // Open ocean must read as sea.
        #expect(!WorldMap.isLand(GeoCoordinate(longitude: -150.0, latitude: 10.0)))  // Mid-Pacific
        #expect(!WorldMap.isLand(GeoCoordinate(longitude: -35.0, latitude: 25.0)))  // Mid-Atlantic
    }

    // MARK: - FlightArcMap Packets

    @Test func flightArcPacketsReflectPerDirectionTrafficAndStandbyGating() {
        let home = GeoCoordinate(longitude: 121.47, latitude: 31.23)
        let activeRoute = HeroMapRoute(
            place: ExitPlaceInference.infer(from: "Tokyo-02", locale: en),
            coordinate: GeoCoordinate(longitude: 139.69, latitude: 35.69),
            share: 1.0,
            isStandby: false
        )
        let standbyRoute = HeroMapRoute(
            place: ExitPlaceInference.infer(from: "HK-01", locale: en),
            coordinate: GeoCoordinate(longitude: 114.17, latitude: 22.32),
            share: 1.0,
            isStandby: true
        )
        let size = CGSize(width: 360, height: 164)
        let plot = FlightArcMap.plotRect(in: size)
        let legibility = HeroLegibility(textRects: [])

        let activeFrame = FlightArcMap.targetFrame(home: home, routes: [activeRoute], in: size)
        let activeGeometry = RouteGeometry(
            plot: plot,
            frame: activeFrame,
            home: home,
            routes: [activeRoute],
            legibility: legibility
        )

        // Download-only (down > 0, up == 0): blue download packets only.
        let downloadOnly = activeGeometry.packets(
            phase: 0.25,
            legibility: legibility,
            hasDownloadTraffic: true,
            hasUploadTraffic: false
        )
        #expect(downloadOnly.map(\.direction) == [.download])
        #expect(
            FlightArcMap.showsPackets(
                isStopped: false, routes: [activeRoute], hasDownloadTraffic: true, hasUploadTraffic: false))

        // Upload-only (down == 0, up > 0): orange upload packets only.
        let uploadOnly = activeGeometry.packets(
            phase: 0.25,
            legibility: legibility,
            hasDownloadTraffic: false,
            hasUploadTraffic: true
        )
        #expect(uploadOnly.map(\.direction) == [.upload])
        #expect(
            FlightArcMap.showsPackets(
                isStopped: false, routes: [activeRoute], hasDownloadTraffic: false, hasUploadTraffic: true))

        // Both directions active: both download and upload packets.
        let both = activeGeometry.packets(
            phase: 0.25,
            legibility: legibility,
            hasDownloadTraffic: true,
            hasUploadTraffic: true
        )
        #expect(both.map(\.direction) == [.download, .upload])
        #expect(
            FlightArcMap.showsPackets(
                isStopped: false, routes: [activeRoute], hasDownloadTraffic: true, hasUploadTraffic: true))

        // Neither direction active (0, 0): no packets and timeline gated off.
        let neither = activeGeometry.packets(
            phase: 0.25,
            legibility: legibility,
            hasDownloadTraffic: false,
            hasUploadTraffic: false
        )
        #expect(neither.isEmpty)
        #expect(
            !FlightArcMap.showsPackets(
                isStopped: false, routes: [activeRoute], hasDownloadTraffic: false, hasUploadTraffic: false))

        // Standby-only route or stopped state never emits packets or runs timeline.
        let standbyFrame = FlightArcMap.targetFrame(home: home, routes: [standbyRoute], in: size)
        let standbyGeometry = RouteGeometry(
            plot: plot,
            frame: standbyFrame,
            home: home,
            routes: [standbyRoute],
            legibility: legibility
        )
        #expect(
            standbyGeometry.packets(
                phase: 0.25,
                legibility: legibility,
                hasDownloadTraffic: true,
                hasUploadTraffic: true
            ).isEmpty
        )
        #expect(
            !FlightArcMap.showsPackets(
                isStopped: false, routes: [standbyRoute], hasDownloadTraffic: true, hasUploadTraffic: true))
        #expect(
            !FlightArcMap.showsPackets(
                isStopped: true, routes: [activeRoute], hasDownloadTraffic: true, hasUploadTraffic: true))
    }

    private func makeConnection(id: String, chains: [String], upload: Int, download: Int) -> Connection {
        Connection(
            id: id,
            upload: upload,
            download: download,
            start: "2026-12-08T00:00:00Z",
            chains: chains,
            rule: "MATCH",
            rulePayload: "",
            metadata: ConnectionMetadata(
                network: "tcp",
                type: "HTTPS",
                sourceIP: "127.0.0.1",
                sourcePort: "1234",
                destinationIP: "1.1.1.1",
                destinationPort: "443",
                host: "example.com",
                process: "",
                processPath: ""
            )
        )
    }
}
