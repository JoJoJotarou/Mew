import CoreFoundation
import Foundation

/// How recorded responses are stored and compared. A REST fixture is
/// `{"status": <code>, "body": <JSON, a string, or null when empty>}`; a WebSocket fixture
/// is the array of its first messages. Values stay as the core sent them; only the
/// structure is compared.
enum Fixtures {
    static func rest(_ response: ControllerClient.Response) throws -> Data {
        let body: Any =
            if response.body.isEmpty {
                NSNull()
            } else if let json = try? JSONSerialization.jsonObject(with: response.body, options: .fragmentsAllowed) {
                json
            } else {
                String(decoding: response.body, as: UTF8.self)
            }
        return try encode(["status": response.status, "body": body])
    }

    static func messages(_ messages: [Data]) throws -> Data {
        try encode(messages.map { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) })
    }

    /// Pretty-printed with sorted keys, so a re-record diffs line by line.
    private static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            + Data("\n".utf8)
    }

    /// Where `fixture` and `live` differ in structure: key paths present on one side only,
    /// and values of different JSON types. An array's elements merge into one shape (the
    /// union of their keys and types), and an array that is empty on one side only is a
    /// difference. Keys naming a 127.0.0.1 URL compare without the port, which each run
    /// picks anew; keys that differ only in the port are counted, not merged. A REST
    /// fixture's status must match exactly.
    static func differences(fixture: Data, live: Data) throws -> [String] {
        let fixture = try JSONSerialization.jsonObject(with: fixture, options: .fragmentsAllowed)
        let live = try JSONSerialization.jsonObject(with: live, options: .fragmentsAllowed)
        var found: [String] = []
        if let fixture = fixture as? [String: Any], let live = live as? [String: Any],
            let expected = fixture["status"] as? Int, let actual = live["status"] as? Int, expected != actual
        {
            found.append("$.status: fixture has \(expected), the core answered \(actual)")
        }
        Shape(fixture).compare(with: Shape(live), at: "$", into: &found)
        return found
    }
}

/// The structure of one or more JSON values: the types seen and, below objects and
/// arrays, the merged structure of their members.
private final class Shape {
    private var kinds: Set<String> = []
    /// Object members by key with the port of a 127.0.0.1 URL removed, and the most keys
    /// one object had that map to it.
    private var fields: [String: (shape: Shape, count: Int)] = [:]
    /// The merged elements of every non-empty array; nil when all were empty.
    private var elements: Shape?

    init(_ value: Any) { add(value) }

    private func add(_ value: Any) {
        switch value {
        case let object as [String: Any]:
            kinds.insert("object")
            var counts: [String: Int] = [:]
            for (key, member) in object {
                let key = key.replacingOccurrences(
                    of: #"127\.0\.0\.1:\d+"#, with: "127.0.0.1:<port>", options: .regularExpression)
                counts[key, default: 0] += 1
                if let field = fields[key] {
                    field.shape.add(member)
                } else {
                    fields[key] = (Shape(member), 0)
                }
            }
            for (key, count) in counts where count > fields[key]?.count ?? 0 {
                fields[key]?.count = count
            }
        case let array as [Any]:
            kinds.insert("array")
            for element in array {
                if let elements { elements.add(element) } else { elements = Shape(element) }
            }
        case is NSNull: kinds.insert("null")
        case let number as NSNumber: kinds.insert(CFGetTypeID(number) == CFBooleanGetTypeID() ? "bool" : "number")
        case is String: kinds.insert("string")
        default: kinds.insert("\(type(of: value))")
        }
    }

    func compare(with live: Shape, at path: String, into found: inout [String]) {
        if kinds != live.kinds {
            found.append("\(path): fixture has \(Self.describe(kinds)), the core sent \(Self.describe(live.kinds))")
        }
        for key in Set(fields.keys).union(live.fields.keys).sorted() {
            let keyPath = path + Self.component(key)
            switch (fields[key], live.fields[key]) {
            case (let expected?, let actual?):
                if expected.count != actual.count {
                    found.append(
                        "\(keyPath): \(expected.count) keys like it in the fixture, \(actual.count) from the core")
                }
                expected.shape.compare(with: actual.shape, at: keyPath, into: &found)
            case (.some, nil): found.append("\(keyPath): in the fixture, missing from the core")
            case (nil, .some): found.append("\(keyPath): sent by the core, missing from the fixture")
            case (nil, nil): break
            }
        }
        switch (elements, live.elements) {
        case (let expected?, let actual?): expected.compare(with: actual, at: path + "[]", into: &found)
        case (.some, nil): found.append("\(path)[]: the fixture has elements, the core sent only empty arrays")
        case (nil, .some): found.append("\(path)[]: the core sent elements, the fixture has only empty arrays")
        case (nil, nil): break
        }
    }

    private static func describe(_ kinds: Set<String>) -> String {
        kinds.sorted().joined(separator: " or ")
    }

    private static func component(_ key: String) -> String {
        key.range(of: #"^[A-Za-z_][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil
            ? ".\(key)" : "[\"\(key)\"]"
    }
}
