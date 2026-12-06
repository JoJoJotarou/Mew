import Foundation

/// The pinned core's recorded answers in `Fixtures/<MIHOMO_VERSION>/`, for decoding tests.
/// The version comes from `App/Configs/Runtime.xcconfig`, so bumping the pin without
/// recording (`make test-core RECORD=1`) fails here.
enum Recorded {
    struct Missing: Error, CustomStringConvertible {
        let description: String
    }

    /// The body of a REST fixture, such as `GET-proxies`.
    static func body(_ fixture: String) throws -> Data {
        let data = try Data(contentsOf: try directory().appending(path: "\(fixture).json"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let body = object["body"]
        else { throw Missing(description: "\(fixture).json has no body") }
        return try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
    }

    /// The messages of a WebSocket fixture, such as `WS-traffic`.
    static func messages(_ fixture: String) throws -> [Data] {
        let data = try Data(contentsOf: try directory().appending(path: "\(fixture).json"))
        guard let messages = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw Missing(description: "\(fixture).json is not an array of messages")
        }
        return try messages.map { try JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
    }

    private static func directory() throws -> URL {
        let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let xcconfig = tests.appending(path: "../../../App/Configs/Runtime.xcconfig").standardized
        let text = try String(contentsOf: xcconfig, encoding: .utf8)
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if parts.count == 2, parts[0] == "MIHOMO_VERSION" {
                return tests.appending(path: "Fixtures/\(parts[1])")
            }
        }
        throw Missing(description: "no MIHOMO_VERSION in \(xcconfig.path)")
    }
}
