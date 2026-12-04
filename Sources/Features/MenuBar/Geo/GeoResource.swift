import Foundation

/// A world-map resource that ships inside the MenuBar feature's bundle.
enum GeoResourceError: LocalizedError {
    case missing(String)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name): "\(name) is missing from the MenuBar bundle"
        case .corrupt(let reason): "\(reason)"
        }
    }
}

enum GeoResource {
    /// Reads a resource from `Bundle.module`. Its contents are the app's own data, so
    /// anything unexpected in it is corruption, not input to recover from.
    static func data(_ name: String, _ fileExtension: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: fileExtension) else {
            throw GeoResourceError.missing("\(name).\(fileExtension)")
        }
        return try Data(contentsOf: url)
    }
}
