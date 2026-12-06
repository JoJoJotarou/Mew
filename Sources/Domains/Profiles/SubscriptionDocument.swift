import Foundation
import Yams

/// Reads a subscription into YAML nodes that serialize back to what the core reads from the
/// original: Yams writes every scalar without its tag, so a `!!str` scalar is quoted and other
/// scalar tags are rejected.
enum SubscriptionDocument {
    /// Far above a large real subscription (tens of thousands of rules), far below what an
    /// alias bomb expands to.
    static let nodeLimit = 2_000_000

    static func parse(_ data: Data) throws(ProfileComposerError) -> Node {
        guard let text = String(data: data, encoding: .utf8) else {
            throw .notYAML(problem: "not UTF-8 text", line: nil)
        }
        guard let document = try compose(text, Resolver.default), document.mapping != nil else {
            throw .rootNotMapping
        }
        try count(document)
        // Yams resolves a tag in place the first time it is read (hashing a key reads it), which
        // erases whether the text named it. A second parse resolves every untagged plain scalar
        // to a mark instead, so a tag still seen there was written.
        let marking: Resolver
        do {
            marking = Resolver.basic.appending(try Resolver.Rule(untagged, "^"))
        } catch {
            preconditionFailure("the pattern ^ is a valid regular expression: \(error)")
        }
        guard let marked = try compose(text, marking) else { throw .rootNotMapping }
        var check = Check()
        return try check.visit(document, marked) ?? document
    }

    private static func compose(_ text: String, _ resolver: Resolver) throws(ProfileComposerError) -> Node? {
        do {
            return try Yams.compose(yaml: text, resolver)
        } catch let error as YamlError {
            throw describe(error)
        } catch {
            throw .notYAML(problem: String(describing: error), line: nil)
        }
    }

    /// Aliases parse as shared copies, but every later walk and the serializer visit each one.
    /// Counting first, without looking into scalars, keeps an alias bomb's cost bounded and small.
    private static func count(_ document: Node) throws(ProfileComposerError) {
        var budget = nodeLimit
        func visit(_ node: Node) -> Bool {
            budget -= 1
            guard budget >= 0 else { return false }
            switch node {
            case .mapping(let mapping): return mapping.allSatisfy { visit($0.value) }
            case .sequence(let sequence): return sequence.allSatisfy(visit)
            case .scalar, .alias: return true
            }
        }
        guard visit(document) else { throw .tooLarge(limit: nodeLimit) }
    }

    /// What the marking parse resolves an untagged plain scalar to.
    static let untagged = Tag.Name(rawValue: "tag:mew,2026:untagged")

    /// The mapping with its YAML merge keys (`<<: *base`) written out as plain keys, so a key
    /// Mew owns cannot hide in a merged base. Explicit keys win, then earlier merge sources,
    /// as in YAML; merged keys take the place of the merge key.
    static func expandingMerges(_ node: Node, at path: [String]) throws(ProfileComposerError) -> Node {
        guard let mapping = node.mapping, mapping.contains(where: { isMergeKey($0.key) }) else { return node }
        var seen = Set(mapping.compactMap { isMergeKey($0.key) ? nil : $0.key.string })
        var pairs: [(Node, Node)] = []
        for pair in mapping {
            guard isMergeKey(pair.key) else {
                pairs.append((pair.key, pair.value))
                continue
            }
            let sources = pair.value.sequence.map(Array.init) ?? [pair.value]
            for source in sources {
                guard let merged = try expandingMerges(source, at: path).mapping else {
                    throw .invalidMerge(path: path)
                }
                for merge in merged where seen.insert(merge.key.string ?? "").inserted {
                    pairs.append((merge.key, merge.value))
                }
            }
        }
        return Node(pairs, mapping.tag, mapping.style)
    }

    /// A plain `<<` key, which YAML and the core read as a merge.
    static func isMergeKey(_ key: Node) -> Bool {
        guard case .scalar(let scalar) = key else { return false }
        return scalar.string == "<<" && (scalar.style == .plain || scalar.style == .any)
    }

    // The parser's errors carry the whole subscription text, credentials included; keep only
    // the problem and where it is.
    private static func describe(_ error: YamlError) -> ProfileComposerError {
        switch error {
        // Yams checks duplicates as it composes each mapping and reports the key that sorts
        // first among that mapping's duplicates, with the line of its first occurrence. The
        // others come as names without a line and no key comes with its parents, so neither the
        // earliest duplicate nor its path can be told; the key and line given are a real one.
        case .duplicatedKeysInMapping(let duplicates, let context):
            return .duplicateKey(path: [duplicates.first ?? ""], line: context.mark.line)
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _),
            .composer(_, let problem, let mark, _):
            return .notYAML(problem: problem, line: mark.line)
        case .reader(let problem, _, _, _):
            return .notYAML(problem: problem, line: nil)
        default:
            return .notYAML(problem: String(describing: error), line: nil)
        }
    }
}

/// One walk over a counted document: rejects keys the core would read as one or cannot read,
/// and restyles tagged scalars. Returns nil for an unchanged node,
/// so untouched subtrees, including alias copies, stay shared.
private struct Check {
    /// Keys and sequence positions from the root; positions become text only in an error.
    var path: [PathStep] = []

    enum PathStep {
        case key(String)
        case index(Int)
    }

    var location: [String] {
        path.map {
            switch $0 {
            case .key(let key): key
            case .index(let index): String(index)
            }
        }
    }

    /// `marked` is the same node from the marking parse, which tells which tags the text named.
    mutating func visit(_ node: Node, _ marked: Node) throws(ProfileComposerError) -> Node? {
        switch (node, marked) {
        case (.scalar(let scalar), .scalar(let markedScalar)):
            return try faithful(scalar, markedScalar).map(Node.scalar)
        case (.mapping(let mapping), .mapping(let markedMapping)):
            let tag = markedMapping.tag.typeName
            guard tag == .implicit || tag == .map else { throw .unsupportedTag(path: location) }
            var keys = Set<String>()
            // Built only once something changes, so an unchanged subtree costs no copy.
            var pairs: [(Node, Node)]?
            for (index, (pair, markedPair)) in zip(mapping, markedMapping).enumerated() {
                // Yams already rejected keys that are equal nodes; `1` and `"1"` are not, but the
                // core reads both as the same string.
                guard case .scalar(let keyScalar) = pair.key, case .scalar(let markedKey) = markedPair.key else {
                    throw .nonStringKey(path: location)
                }
                let key = keyScalar.string
                guard keys.insert(key).inserted else {
                    throw .duplicateKey(path: location + [key], line: keyScalar.mark?.line)
                }
                path.append(.key(key))
                let newKey = try faithful(keyScalar, markedKey).map(Node.scalar)
                let newValue = try visit(pair.value, markedPair.value)
                path.removeLast()
                if pairs == nil, newKey != nil || newValue != nil {
                    pairs = mapping.prefix(index).map { ($0.key, $0.value) }
                }
                pairs?.append((newKey ?? pair.key, newValue ?? pair.value))
            }
            return pairs.map { Node($0, mapping.tag, mapping.style) }
        case (.sequence(let sequence), .sequence(let markedSequence)):
            let tag = markedSequence.tag.typeName
            guard tag == .implicit || tag == .seq else { throw .unsupportedTag(path: location) }
            var nodes: [Node]?
            for (index, (value, markedValue)) in zip(sequence, markedSequence).enumerated() {
                path.append(.index(index))
                let newValue = try visit(value, markedValue)
                path.removeLast()
                if nodes == nil, newValue != nil { nodes = Array(sequence.prefix(index)) }
                nodes?.append(newValue ?? value)
            }
            return nodes.map { Node($0, sequence.tag, sequence.style) }
        default:
            // Both parses read the same text, so they have the same shape; Yams resolves aliases
            // while composing, so none reach here.
            return nil
        }
    }

    /// The scalar restyled so the core still reads a string, nil when it needs nothing. An
    /// untagged quoted scalar carries `!!str` from the parser and needs nothing.
    private func faithful(_ scalar: Node.Scalar, _ marked: Node.Scalar) throws(ProfileComposerError) -> Node.Scalar? {
        let plain = scalar.style == .plain || scalar.style == .any
        let tag = marked.tag.typeName
        switch tag {
        case .implicit, SubscriptionDocument.untagged:
            return nil
        case .str:
            guard plain else { return nil }
            var quoted = scalar
            quoted.style = .doubleQuoted
            return quoted
        case .merge:
            guard plain, scalar.string == "<<" else { throw .unsupportedTag(path: location) }
            return nil
        default:
            // Yams writes every scalar without its tag, and the core's YAML library reads plain
            // numbers, booleans and nulls by rules of its own; rather than imitate them, an
            // explicit !!int, !!float, !!bool or !!null fails here, as do `!`, custom tags,
            // !!binary, !!timestamp and the like. Real subscriptions hardly ever tag scalars.
            throw .unsupportedTag(path: location)
        }
    }
}

extension Tag {
    /// The tag as parsed: `implicit` when the text named none.
    fileprivate var typeName: Tag.Name { Tag.Name(rawValue: rawValue) }
}
