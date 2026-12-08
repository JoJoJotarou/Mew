import Foundation

/// A subscription the user added: where it comes from, how often it updates, and how the
/// last updates went. Its text lives beside it in the profile store, never in the record.
public struct Subscription: Codable, Sendable, Equatable, Identifiable {
    /// Names the subscription's folder; a new one is a UUID string, always a safe folder name.
    public let id: String
    public var name: String
    public var url: URL
    /// The user's interval, which wins over the server's.
    public var updateInterval: TimeInterval?
    /// The interval the server sent with the last successful update.
    public var serverUpdateInterval: TimeInterval?
    public var lastUpdated: Date?
    public var usage: SubscriptionUsage?
    /// Cleared by the next successful update.
    public var lastFailure: SubscriptionFailure?
    public var consecutiveFailures: Int

    public init(id: String = UUID().uuidString, name: String, url: URL, updateInterval: TimeInterval? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.updateInterval = updateInterval
        serverUpdateInterval = nil
        lastUpdated = nil
        usage = nil
        lastFailure = nil
        consecutiveFailures = 0
    }
}

/// Traffic and plan end, as the server reports them in `subscription-userinfo`. A field the
/// server leaves out or garbles is nil.
public struct SubscriptionUsage: Codable, Sendable, Equatable {
    /// Bytes.
    public var upload: Int64?
    public var download: Int64?
    public var total: Int64?
    public var expire: Date?

    public init(upload: Int64? = nil, download: Int64? = nil, total: Int64? = nil, expire: Date? = nil) {
        self.upload = upload
        self.download = download
        self.total = total
        self.expire = expire
    }

    /// Whole days remaining until `expire` (rounded up, minimum 1) when still in the future
    /// and within `window`; nil when `expire` is missing, already elapsed, or outside `window`.
    public func daysUntilExpiry(within window: TimeInterval, now: Date) -> Int? {
        guard let expire else { return nil }
        let remaining = expire.timeIntervalSince(now)
        guard remaining > 0, remaining <= window else { return nil }
        return max(1, Int(ceil(remaining / 86_400)))
    }
}

public struct SubscriptionFailure: Codable, Sendable, Equatable {
    public var date: Date
    public var reason: SubscriptionError

    public init(date: Date, reason: SubscriptionError) {
        self.date = date
        self.reason = reason
    }
}

public enum SubscriptionError: Error, Equatable, Codable {
    case notHTTPS
    case redirectedToNonHTTPS
    case tooLarge(limit: Int)
    case httpStatus(Int)
    case timedOut
    /// The system's error: its `URLError` code and description.
    case unreachable(code: Int, problem: String)
    /// The server answered with something the composer cannot use.
    case invalidProfile(ProfileComposerError)
}

/// What a subscription server says beside the text.
public struct SubscriptionHeaders: Sendable, Equatable {
    /// Nil when the server sends no `subscription-userinfo`.
    public var usage: SubscriptionUsage?
    /// From `profile-update-interval`, in hours on the wire.
    public var updateInterval: TimeInterval?
    /// From `content-disposition`, sanitized to a plain name without path or extension.
    public var serverName: String?

    /// Header names match in any case. A malformed field reads as missing.
    public init(_ headers: [String: String]) {
        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        if let value = header("profile-update-interval")?.trimmingCharacters(in: .whitespaces),
            let hours = Int(value), (1...168).contains(hours)
        {
            updateInterval = TimeInterval(hours) * 3_600
        }
        if let disposition = header("content-disposition") {
            serverName = Self.parseContentDispositionName(disposition)
        }
        if let value = header("subscription-userinfo") {
            var usage = SubscriptionUsage()
            for field in value.split(separator: ";") {
                let pair = field.split(separator: "=", maxSplits: 1)
                guard pair.count == 2, let number = Self.count(pair[1]) else { continue }
                switch pair[0].trimmingCharacters(in: .whitespaces).lowercased() {
                case "upload": usage.upload = number
                case "download": usage.download = number
                case "total": usage.total = number
                // 0 is how servers say the plan never ends.
                case "expire" where number > 0: usage.expire = Date(timeIntervalSince1970: TimeInterval(number))
                default: continue
                }
            }
            self.usage = usage
        }
    }

    private static let strippedExtensions = [".yaml", ".yml", ".txt", ".conf"]
    private static let maxServerNameLength = 128

    private static func parseContentDispositionName(_ header: String) -> String? {
        var extendedFilename: String?
        var fallbackFilename: String?

        for parameter in splitParameters(header) {
            let pair = parameter.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawValue = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)

            if key == "filename*", extendedFilename == nil {
                extendedFilename = parseExtendedFilename(rawValue)
            } else if key == "filename", fallbackFilename == nil {
                fallbackFilename = parsePlainFilename(rawValue)
            }
        }

        return extendedFilename ?? fallbackFilename
    }

    /// Splits `;`-delimited header parameters while ignoring `;` inside quoted parameter values.
    private static func splitParameters(_ header: String) -> [Substring] {
        var parts: [Substring] = []
        var start = header.startIndex
        var index = header.startIndex
        var quote: Character?
        var afterEquals = false

        while index < header.endIndex {
            let ch = header[index]
            if let activeQuote = quote {
                if activeQuote == "\"", ch == "\\" {
                    let next = header.index(after: index)
                    if next < header.endIndex {
                        index = header.index(after: next)
                        continue
                    }
                } else if ch == activeQuote {
                    quote = nil
                }
            } else {
                if ch == ";" {
                    parts.append(header[start..<index])
                    start = header.index(after: index)
                    afterEquals = false
                } else if ch == "=" {
                    afterEquals = true
                } else if ch == "\"" {
                    quote = "\""
                    afterEquals = false
                } else if ch == "'", afterEquals {
                    quote = "'"
                    afterEquals = false
                } else if !ch.isWhitespace {
                    afterEquals = false
                }
            }
            index = header.index(after: index)
        }
        parts.append(header[start..<header.endIndex])
        return parts
    }

    private static func parseExtendedFilename(_ rawValue: String) -> String? {
        let strippedOuter = unescapeQuotedString(stripMatchingQuotes(rawValue))
        let pieces = strippedOuter.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard pieces.count == 3 else { return nil }
        let valuePart = stripMatchingQuotes(String(pieces[2]))
        guard let decoded = valuePart.removingPercentEncoding else { return nil }
        return sanitizeFilename(decoded)
    }

    private static func parsePlainFilename(_ rawValue: String) -> String? {
        let unquoted = stripMatchingQuotes(rawValue)
        let unescaped = unescapeQuotedString(unquoted)
        // Many subscription panels percent-encode UTF-8 names inside plain `filename=` instead of `filename*=`.
        let decoded =
            containsPercentEncoding(unescaped) ? (unescaped.removingPercentEncoding ?? unescaped) : unescaped
        return sanitizeFilename(decoded)
    }

    private static func stripMatchingQuotes(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, let last = text.last,
            (first == "\"" && last == "\"") || (first == "'" && last == "'")
        else { return text }
        return String(text.dropFirst().dropLast())
    }

    private static func unescapeQuotedString(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if ch == "\\" {
                let next = text.index(after: index)
                if next < text.endIndex, text[next] == "\"" || text[next] == "\\" {
                    result.append(text[next])
                    index = text.index(after: next)
                    continue
                }
            }
            result.append(ch)
            index = text.index(after: index)
        }
        return result
    }

    private static func containsPercentEncoding(_ text: String) -> Bool {
        var index = text.startIndex
        while let percent = text[index...].firstIndex(of: "%") {
            let first = text.index(after: percent)
            guard first < text.endIndex else { break }
            let second = text.index(after: first)
            guard second < text.endIndex else { break }
            if text[first].isHexDigit, text[second].isHexDigit {
                return true
            }
            index = first
        }
        return false
    }

    private static func sanitizeFilename(_ raw: String) -> String? {
        let withoutControls = String(
            raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        )
        let trimmed = withoutControls.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lastComponent =
            trimmed.split(
                omittingEmptySubsequences: false,
                whereSeparator: { $0 == "/" || $0 == "\\" }
            ).last.map(String.init) ?? ""
        var component = lastComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !component.isEmpty else { return nil }

        let lower = component.lowercased()
        for ext in strippedExtensions where lower.hasSuffix(ext) {
            let stem = String(component.dropLast(ext.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stem.isEmpty else { return nil }
            component = stem
            break
        }

        var finalName = component.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalName.count > maxServerNameLength {
            finalName = String(finalName.prefix(maxServerNameLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return finalName.isEmpty ? nil : finalName
    }

    /// A non-negative whole number, also written as a decimal or in scientific notation
    /// (`1.5E10`), which some servers send.
    private static func count(_ text: Substring) -> Int64? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let number = Int64(text) { return number >= 0 ? number : nil }
        // Double alone also reads hexadecimal (0x1p3), infinity and NaN.
        guard text.allSatisfy({ $0.isASCII && ($0.isNumber || ".eE+-".contains($0)) }),
            let number = Double(text), number.isFinite, number >= 0, number < 9.2e18
        else { return nil }
        return Int64(number)
    }
}

extension Subscription {
    public static let defaultUpdateInterval: TimeInterval = 24 * 3_600
    public static let firstRetryDelay: TimeInterval = 5 * 60
    public static let longestRetryDelay: TimeInterval = 6 * 3_600
    public static let shortestUpdateInterval: TimeInterval = 3_600

    /// The user's interval, else the server's, else a day; at most one update an hour,
    /// whatever was set.
    public var effectiveUpdateInterval: TimeInterval {
        max(updateInterval ?? serverUpdateInterval ?? Self.defaultUpdateInterval, Self.shortestUpdateInterval)
    }

    /// How long after the last failure the next attempt waits: 5 minutes, tripled for each
    /// failure in a row, never past the update interval or 6 hours, nor under 5 minutes.
    /// Nil after a success.
    public var retryDelay: TimeInterval? {
        guard lastFailure != nil else { return nil }
        let ceiling = max(min(effectiveUpdateInterval, Self.longestRetryDelay), Self.firstRetryDelay)
        var delay = Self.firstRetryDelay
        // Stops at the ceiling, however large the count.
        var failures = 1
        while failures < consecutiveFailures, delay < ceiling {
            delay *= 3
            failures += 1
        }
        return min(delay, ceiling)
    }

    /// When the subscription should update next; a time not after `now` means now. A last
    /// attempt dated after `now` (the clock moved back) counts from `now`.
    public func nextUpdate(now: Date) -> Date {
        if let lastFailure, let retryDelay {
            return min(lastFailure.date, now).addingTimeInterval(retryDelay)
        }
        guard let lastUpdated else { return now }
        return min(lastUpdated, now).addingTimeInterval(effectiveUpdateInterval)
    }
}
