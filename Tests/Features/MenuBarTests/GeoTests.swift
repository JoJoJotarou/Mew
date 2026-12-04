import Foundation
import RenderSupport
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The bundled world map: land and sea from the 0.25° mask, and the place lookups the
/// panel reads a node's name with.
struct GeoTests {
    @Test func land() {
        let places = [
            ("Beijing", GeoPoint(longitude: 116.4, latitude: 39.9)),
            ("Denver", GeoPoint(longitude: -105.0, latitude: 39.7)),
            ("Paris", GeoPoint(longitude: 2.35, latitude: 48.86)),
            ("São Paulo", GeoPoint(longitude: -46.6, latitude: -23.5)),
        ]
        for (name, point) in places {
            #expect(WorldMap.isLand(point), "\(name) is land")
        }
    }

    @Test func sea() {
        let points = [
            GeoPoint(longitude: -150, latitude: 0),
            GeoPoint(longitude: -30, latitude: 30),
            GeoPoint(longitude: 80, latitude: -20),
            GeoPoint(longitude: 0, latitude: 0),
        ]
        for point in points {
            #expect(!WorldMap.isLand(point), "\(point.longitude), \(point.latitude) is sea")
        }
    }

    /// The map frames the Pacific on 0–360° coordinates, so the same place arrives as
    /// 238.1° as well as −121.9°.
    @Test func longitudeWraps() {
        let denver = GeoPoint(longitude: -105.0, latitude: 39.7)
        #expect(WorldMap.isLand(GeoPoint(longitude: 255.0, latitude: 39.7)) == WorldMap.isLand(denver))
        #expect(
            WorldMap.isLand(GeoPoint(longitude: 180, latitude: 0))
                == WorldMap.isLand(GeoPoint(longitude: -180, latitude: 0)))
    }

    @Test func airport() throws {
        let lax = try #require(Places.airport("LAX"))
        #expect(distance(lax, GeoPoint(longitude: -118.41, latitude: 33.94)) <= 0.5)
        #expect(Places.airport("lax") == lax)
    }

    @Test func country() throws {
        let japan = try #require(Places.country("JP"))
        #expect((122...146).contains(japan.longitude) && (24...46).contains(japan.latitude))
        #expect(WorldMap.isLand(japan), "the label point of Japan is on land")
    }

    /// Only Cloudflare data centres are kept, each with its country.
    @Test func dataCentre() throws {
        #expect(Places.airportCountry("SIN") == "SG")
        #expect(Places.airportCountry("sjc") == "US")
        #expect(Places.airport("NRT") != nil)
        // Lhasa has an airport and no data centre.
        #expect(Places.airport("LXA") == nil)
    }

    /// Every hand-curated city names a data centre the table has.
    @Test func everyCityHasADataCentre() {
        for city in City.all {
            #expect(Places.airport(city.airport) != nil, "\(city.english): \(city.airport)")
        }
    }

    @Test func guessCarriesTheCountry() throws {
        let tokyo = try #require(Places.guessPlace(fromNodeName: "🇯🇵【亚洲】东京06丨原生【2x】"))
        #expect(tokyo.country == "JP")
        #expect(tokyo.airport == "NRT")
        let japan = try #require(Places.guessPlace(fromNodeName: "🇯🇵【亚洲】日本01丨直连"))
        #expect(japan.country == "JP")
        #expect(japan.airport == nil)
    }

    /// Real names from the subscriptions: a city, a flag, or a country name.
    @Test func guessFromNodeName() throws {
        let names: [(name: String, expected: GeoPoint)] = [
            ("🇺🇸【北美洲】洛杉矶03丨Vless", GeoPoint(longitude: -118.24, latitude: 34.05)),
            ("🇯🇵【亚洲】东京06丨原生【2x】", GeoPoint(longitude: 139.69, latitude: 35.69)),
            ("🇭🇰【亚洲】香港01丨直连", GeoPoint(longitude: 114.17, latitude: 22.32)),
            ("美国01原生", GeoPoint(longitude: -98.0, latitude: 39.0)),
            ("🇸🇬 【亚洲】新加坡01丨Vless", GeoPoint(longitude: 103.82, latitude: 1.35)),
        ]
        for (name, expected) in names {
            let point = try #require(Places.guess(fromNodeName: name), "\(name) names no known place")
            #expect(distance(point, expected) <= 3, "\(name) resolved to \(point)")
        }
    }

    /// An English city name, and a name that is only a flag.
    @Test func guessFromEnglishNameAndFlag() throws {
        let frankfurt = try #require(Places.guess(fromNodeName: "Germany Frankfurt 01"))
        #expect(distance(frankfurt, GeoPoint(longitude: 8.68, latitude: 50.11)) <= 3)
        let germany = try #require(Places.guess(fromNodeName: "🇩🇪01丨直连"))
        #expect(distance(germany, GeoPoint(longitude: 9.68, latitude: 50.96)) <= 3)
    }

    @Test func unknownName() {
        #expect(Places.guess(fromNodeName: "火星01丨直连") == nil)
        #expect(Places.guess(fromNodeName: "Node 01") == nil)
        #expect(Places.country("ZZ") == nil)
        #expect(Places.airport("ZZZ") == nil)
    }

    /// A damaged resource is an error to log, not a crash; the map then draws all sea.
    @Test func corruptMaskIsAnError() {
        var data = Data("MWL1".utf8)
        // 1 column, 1 row, an unknown format byte.
        data.append(contentsOf: [1, 0, 1, 0, 2])
        #expect(throws: GeoResourceError.self) { try LandMask(data: data) }
    }

    private func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        hypot(a.longitude - b.longitude, a.latitude - b.latitude)
    }
}

/// The whole world as a dot grid, 4pt apart, land dark and sea faint: one look checks
/// that every continent, Japan, the UK, New Zealand and Hawaii came out right.
/// `.build/renders/GeoTests/world.png`.
@MainActor
struct WorldMapRenderTests {
    @Test func world() throws {
        try render(WorldDotGrid(), size: CGSize(width: 2880, height: 1440), function: "world")
    }
}

private struct WorldDotGrid: View {
    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 4
            let radius: CGFloat = 1.1
            let land = GraphicsContext.Shading.color(Color.primary.opacity(0.85))
            let sea = GraphicsContext.Shading.color(Color.primary.opacity(0.07))
            var y = pitch / 2
            while y < size.height {
                var x = pitch / 2
                while x < size.width {
                    let point = GeoPoint(
                        longitude: Double(-180 + 360 * x / size.width),
                        latitude: Double(90 - 180 * y / size.height)
                    )
                    context.fill(
                        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                        with: WorldMap.isLand(point) ? land : sea
                    )
                    x += pitch
                }
                y += pitch
            }
        }
    }
}
