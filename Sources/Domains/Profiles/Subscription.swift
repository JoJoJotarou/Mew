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
        guard let value = header("subscription-userinfo") else { return }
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
