import Foundation

// Generates the MenuBar feature's offline world-map resources into the output directory:
//   world-land.bin  a 0.25° land mask (1440 × 720 cells, row 0 at 90°N, column 0 at
//                   180°W), run-length encoded per row with varint run lengths and, when
//                   that is smaller, deflated with zlib
//   places.json     ISO 3166-1 alpha-2 → [longitude, latitude] label points, and
//                   Cloudflare data-centre IATA code → [longitude, latitude, ISO 3166-1
//                   alpha-2]. Time zones are not bundled: the app reads the system's
//                   /usr/share/zoneinfo/zone.tab.
// Run it through scripts/dev/generate-world-map.sh, which downloads the pinned sources.
//
// Sources, all public domain:
// - Natural Earth 1:50m land and admin-0 countries, v5.1.2 (2022-05-01),
//   https://github.com/nvkelso/natural-earth-vector/releases/tag/v5.1.2
// - OurAirports airports.csv, https://davidmegginson.github.io/ourairports-data/airports.csv
//   (the coordinates of every airport kept)
// Cloudflare's status page (https://www.cloudflarestatus.com/api/v2/components.json) only
// decides which IATA codes to keep: the data centres a /cdn-cgi/trace `colo` can name.
//
// usage: generate-world-map.swift <download directory> <output directory>

let columns = 1440
let rows = 720
let cellSize = 0.25

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("usage: generate-world-map.swift <download directory> <output directory>") }
let downloads = URL(filePath: arguments[1], directoryHint: .isDirectory)
let output = URL(filePath: arguments[2], directoryHint: .isDirectory)

/// A polygon ring as parallel coordinate arrays, with the latitude span the scanline
/// skips it by.
struct Ring {
    let xs: [Double]
    let ys: [Double]
    let minLatitude: Double
    let maxLatitude: Double

    init(_ coordinates: [[Double]]) {
        xs = coordinates.map { $0[0] }
        ys = coordinates.map { $0[1] }
        minLatitude = ys.min() ?? 0
        maxLatitude = ys.max() ?? 0
    }
}

func readJSON(_ url: URL) -> [String: Any] {
    guard let data = try? Data(contentsOf: url) else { fail("cannot read \(url.path)") }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        fail("\(url.path) is not a JSON object")
    }
    return root
}

func features(of url: URL) -> [[String: Any]] {
    guard let features = readJSON(url)["features"] as? [[String: Any]] else {
        fail("\(url.path) has no features array")
    }
    return features
}

/// Every ring of every polygon in a GeoJSON FeatureCollection, outer rings and holes alike.
func loadRings(_ url: URL) -> [Ring] {
    var rings: [Ring] = []
    for feature in features(of: url) {
        guard let geometry = feature["geometry"] as? [String: Any],
            let type = geometry["type"] as? String,
            let coordinates = geometry["coordinates"]
        else { continue }
        if type == "Polygon", let polygons = coordinates as? [[[Double]]] {
            rings += polygons.map(Ring.init)
        } else if type == "MultiPolygon", let polygons = coordinates as? [[[[Double]]]] {
            for polygon in polygons { rings += polygon.map(Ring.init) }
        }
    }
    return rings
}

/// One scanline per row through every ring at once: crossings sorted, then filled in
/// pairs, which is the even-odd rule and so leaves holes and islands in lakes empty or
/// filled correctly.
func rasterize(_ rings: [Ring]) -> [[Bool]] {
    var grid: [[Bool]] = []
    grid.reserveCapacity(rows)
    for row in 0..<rows {
        let latitude = 90 - (Double(row) + 0.5) * cellSize
        var crossings: [Double] = []
        for ring in rings where latitude >= ring.minLatitude && latitude <= ring.maxLatitude {
            let count = ring.xs.count
            var j = count - 1
            for i in 0..<count {
                let yi = ring.ys[i]
                let yj = ring.ys[j]
                if (yi > latitude) != (yj > latitude) {
                    let xi = ring.xs[i]
                    let xj = ring.xs[j]
                    crossings.append(xi + (latitude - yi) * (xj - xi) / (yj - yi))
                }
                j = i
            }
        }
        crossings.sort()
        var cells = [Bool](repeating: false, count: columns)
        var index = 0
        while index + 1 < crossings.count {
            // Cell centres sit at -180 + (column + 0.5) * cellSize.
            let first = max(0, Int(((crossings[index] + 180) / cellSize - 0.5).rounded(.up)))
            let last = min(columns - 1, Int(((crossings[index + 1] + 180) / cellSize - 0.5).rounded(.down)))
            if first <= last {
                for column in first...last { cells[column] = true }
            }
            index += 2
        }
        grid.append(cells)
    }
    return grid
}

func appendVarint(_ value: Int, to bytes: inout [UInt8]) {
    var value = value
    while value >= 0x80 {
        bytes.append(UInt8(value & 0x7F) | 0x80)
        value >>= 7
    }
    bytes.append(UInt8(value))
}

/// Each row as alternating runs starting with sea, so a row that starts on land opens
/// with a zero-length run. The reader sums runs until it has `columns` cells.
func encode(_ grid: [[Bool]]) -> [UInt8] {
    var bytes: [UInt8] = []
    for cells in grid {
        var isLand = false
        var run = 0
        for cell in cells {
            if cell == isLand {
                run += 1
            } else {
                appendVarint(run, to: &bytes)
                isLand = cell
                run = 1
            }
        }
        appendVarint(run, to: &bytes)
    }
    return bytes
}

func writeMask(_ grid: [[Bool]]) {
    let runLengths = encode(grid)
    // Magic, columns, rows, then 0 for plain run lengths or 1 for zlib-deflated ones.
    var data = Data("MWL1".utf8)
    data.append(contentsOf: [
        UInt8(columns & 0xFF), UInt8(columns >> 8),
        UInt8(rows & 0xFF), UInt8(rows >> 8),
    ])
    let deflated = try? (Data(runLengths) as NSData).compressed(using: .zlib) as Data
    if let deflated, deflated.count < runLengths.count {
        data.append(1)
        data.append(deflated)
    } else {
        data.append(0)
        data.append(contentsOf: runLengths)
    }
    do {
        try data.write(to: output.appending(path: "world-land.bin"))
    } catch {
        fail("cannot write world-land.bin: \(error.localizedDescription)")
    }
    print("world-land.bin\t\(data.count)\trun lengths \(runLengths.count) bytes, deflated \(deflated?.count ?? 0)")
}

func rounded(_ value: Double) -> Double {
    let scaled = (value * 100).rounded() / 100
    return scaled == 0 ? 0 : scaled
}

/// ISO 3166-1 alpha-2 → the country's Natural Earth label point.
func loadCountries(_ url: URL) -> [String: [Double]] {
    var table: [String: [Double]] = [:]
    for feature in features(of: url) {
        guard let properties = feature["properties"] as? [String: Any] else { continue }
        var code = properties["ISO_A2"] as? String ?? ""
        if code == "-99" { code = properties["ISO_A2_EH"] as? String ?? "" }
        guard code.count == 2, code != "-99", table[code] == nil else { continue }
        guard let longitude = properties["LABEL_X"] as? Double,
            let latitude = properties["LABEL_Y"] as? Double
        else { continue }
        table[code] = [rounded(longitude), rounded(latitude)]
    }
    return table
}

/// One CSV record as its fields, honouring double quotes and doubled quotes inside them.
func csvFields(of line: String) -> [String] {
    var fields: [String] = []
    var field = ""
    var isQuoted = false
    var index = line.startIndex
    while index < line.endIndex {
        let character = line[index]
        if isQuoted {
            if character == "\"" {
                let next = line.index(after: index)
                if next < line.endIndex, line[next] == "\"" {
                    field.append("\"")
                    index = line.index(after: next)
                    continue
                }
                isQuoted = false
            } else {
                field.append(character)
            }
        } else if character == "\"" {
            isQuoted = true
        } else if character == "," {
            fields.append(field)
            field = ""
        } else if character != "\r" {
            field.append(character)
        }
        index = line.index(after: index)
    }
    fields.append(field)
    return fields
}

/// One airport as `[longitude, latitude, ISO 3166-1 alpha-2]`.
struct Airport: Encodable {
    let longitude: Double
    let latitude: Double
    let country: String

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(longitude)
        try container.encode(latitude)
        try container.encode(country)
    }
}

/// The IATA codes of Cloudflare's data centres, from the status page's component names,
/// which end in "- (IATA)". The download is untrusted: anything else in it is ignored.
func loadColoCodes(_ url: URL) -> Set<String> {
    guard let components = readJSON(url)["components"] as? [[String: Any]] else {
        fail("\(url.path) has no components array")
    }
    var codes: Set<String> = []
    for component in components {
        guard let name = component["name"] as? String,
            let match = name.firstMatch(of: #/\(([A-Z]{3})\)\s*$/#)
        else { continue }
        codes.insert(String(match.1))
    }
    return codes
}

/// IATA code → airport, for the codes given. When several rows share a code, the largest
/// kind of airport wins; a closed airport still marks its city (Berlin's colo is TXL).
func loadAirports(_ url: URL, keeping codes: Set<String>) -> [String: Airport] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { fail("cannot read \(url.path)") }
    var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
    guard !lines.isEmpty else { fail("\(url.path) is empty") }
    let header = csvFields(of: String(lines.removeFirst()))
    guard let typeColumn = header.firstIndex(of: "type"),
        let iataColumn = header.firstIndex(of: "iata_code"),
        let longitudeColumn = header.firstIndex(of: "longitude_deg"),
        let latitudeColumn = header.firstIndex(of: "latitude_deg"),
        let countryColumn = header.firstIndex(of: "iso_country")
    else {
        fail("\(url.path) lacks one of the type, iata_code, longitude_deg, latitude_deg, iso_country columns")
    }
    let rank = ["large_airport": 0, "medium_airport": 1, "small_airport": 2]
    var table: [String: (rank: Int, airport: Airport)] = [:]
    for line in lines {
        let fields = csvFields(of: String(line))
        guard fields.count > max(typeColumn, iataColumn, longitudeColumn, latitudeColumn, countryColumn),
            codes.contains(fields[iataColumn]),
            let longitude = Double(fields[longitudeColumn]), let latitude = Double(fields[latitudeColumn])
        else { continue }
        let kind = rank[fields[typeColumn]] ?? 3
        if let existing = table[fields[iataColumn]], existing.rank <= kind { continue }
        table[fields[iataColumn]] = (
            kind, Airport(longitude: rounded(longitude), latitude: rounded(latitude), country: fields[countryColumn])
        )
    }
    return table.mapValues(\.airport)
}

struct Places: Encodable {
    let countries: [String: [Double]]
    let airports: [String: Airport]
}

func writePlaces(_ url: URL) {
    let countries = loadCountries(downloads.appending(path: "countries/ne_50m_admin_0_countries.geojson"))
    let colos = loadColoCodes(downloads.appending(path: "colos/components.json"))
    // A few hundred data centres; far fewer means the page changed shape.
    guard colos.count >= 200 else { fail("only \(colos.count) Cloudflare data centres in the colo list") }
    let airports = loadAirports(downloads.appending(path: "airports/airports.csv"), keeping: colos)
    guard !countries.isEmpty, !airports.isEmpty else {
        fail("one of the lookups came out empty: \(countries.count) countries, \(airports.count) airports")
    }
    let unplaced = colos.subtracting(airports.keys).sorted()
    let places = Places(countries: countries, airports: airports)
    let encoder = JSONEncoder()
    // Sorted keys keep the file's diff stable; JSONEncoder writes the shortest form of
    // each rounded coordinate, which is what keeps the file small.
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(places) else { fail("cannot encode places.json") }
    do {
        try data.write(to: url)
    } catch {
        fail("cannot write \(url.path): \(error.localizedDescription)")
    }
    print(
        "places.json\t\(data.count)\t\(countries.count) countries, \(airports.count) of \(colos.count) data centres"
            + " (no airport for \(unplaced.joined(separator: " ")))"
    )
}

writeMask(rasterize(loadRings(downloads.appending(path: "land/ne_50m_land.geojson"))))
writePlaces(output.appending(path: "places.json"))
