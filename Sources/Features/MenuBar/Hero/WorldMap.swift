import Foundation
import OSLog

/// Errors decoding bundled offline world-map resources from `MenuBarFeature`'s bundle.
enum GeoResourceError: LocalizedError {
    case missing(String)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name): "\(name) is missing from the MenuBar bundle"
        case .corrupt(let reason): reason
        }
    }
}

/// The land mask in `world-land.bin`: 1440 × 720 cells of 0.25°, row 0 at 90°N, column 0
/// at 180°W. Each row is run lengths of alternating sea and land runs, starting with
/// sea, as varints; the whole run-length stream is zlib-deflated.
///
/// Source: Natural Earth 1:50m land, v5.1.2 (public domain).
struct LandMask: Sendable {
    private static let cellSize = 0.25
    private static let magic: [UInt8] = Array("MWL1".utf8)

    let columns: Int
    let rows: Int
    private let bits: [UInt64]

    init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count > 9, Array(bytes[0..<4]) == Self.magic else {
            throw GeoResourceError.corrupt("world-land.bin does not start with MWL1")
        }
        let columns = Int(bytes[4]) | Int(bytes[5]) << 8
        let rows = Int(bytes[6]) | Int(bytes[7]) << 8
        guard columns > 0, rows > 0, columns <= 8192, rows <= 8192 else {
            throw GeoResourceError.corrupt("world-land.bin has a \(columns) × \(rows) grid")
        }
        var runLengths = Data(bytes[9...])
        switch bytes[8] {
        case 0:
            break
        case 1:
            do {
                runLengths = try (runLengths as NSData).decompressed(using: .zlib) as Data
            } catch {
                throw GeoResourceError.corrupt("world-land.bin does not inflate: \(error.localizedDescription)")
            }
        default:
            throw GeoResourceError.corrupt("world-land.bin has format \(bytes[8])")
        }
        try self.init(columns: columns, rows: rows, runLengths: [UInt8](runLengths))
    }

    private init(columns: Int, rows: Int, runLengths: [UInt8]) throws {
        var bits = [UInt64](repeating: 0, count: (columns * rows + 63) / 64)
        var index = 0
        for row in 0..<rows {
            var column = 0
            var isLand = false
            while column < columns {
                var run = 0
                var shift = 0
                var byte: UInt8
                repeat {
                    guard index < runLengths.count, shift < 21 else {
                        throw GeoResourceError.corrupt("world-land.bin has a broken run length in row \(row)")
                    }
                    byte = runLengths[index]
                    index += 1
                    run |= Int(byte & 0x7F) << shift
                    shift += 7
                } while byte & 0x80 != 0
                guard run <= columns - column else {
                    throw GeoResourceError.corrupt("world-land.bin overruns row \(row)")
                }
                if isLand {
                    for cell in column..<(column + run) {
                        let bit = row * columns + cell
                        bits[bit >> 6] |= 1 << (bit & 63)
                    }
                }
                column += run
                isLand.toggle()
            }
        }
        guard index == runLengths.count else {
            throw GeoResourceError.corrupt("world-land.bin has \(runLengths.count - index) bytes left over")
        }
        self.columns = columns
        self.rows = rows
        self.bits = bits
    }

    /// O(1) cell lookup: returns whether `point` falls on land.
    func contains(_ point: GeoCoordinate) -> Bool {
        let longitude = point.wrappedLongitude
        guard longitude.isFinite, point.latitude.isFinite, abs(point.latitude) <= 90 else { return false }
        let column = Int(((longitude + 180) / Self.cellSize).rounded(.down))
        let row = Int(((90 - point.latitude) / Self.cellSize).rounded(.down))
        guard column >= 0, column < columns, row >= 0, row < rows else { return false }
        let bit = row * columns + column
        return bits[bit >> 6] & (1 << (bit & 63)) != 0
    }
}

/// Land or sea lookup backed by the bundled 0.25° Natural Earth mask (`world-land.bin`).
/// Decoded once on first use and retained for O(1) dot-grid queries.
enum WorldMap {
    static func isLand(_ point: GeoCoordinate) -> Bool {
        mask?.contains(point) ?? false
    }

    static var isLoaded: Bool {
        mask != nil
    }

    private static let mask: LandMask? = {
        do {
            guard let url = Bundle.module.url(forResource: "world-land", withExtension: "bin") else {
                throw GeoResourceError.missing("world-land.bin")
            }
            return try LandMask(data: Data(contentsOf: url))
        } catch {
            Log.menuBar.error(
                "drawing the map as all sea: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }()
}
