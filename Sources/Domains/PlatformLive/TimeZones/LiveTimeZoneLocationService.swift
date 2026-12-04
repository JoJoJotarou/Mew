import Foundation
import Platform

/// Reads the system's zone.tab, which ships with macOS, at each call: the person may
/// change the Mac's time zone while Mew runs. The caller keeps the answer.
public struct LiveTimeZoneLocationService: TimeZoneLocationService {
    private let path: String
    private let timeZone: TimeZone?

    /// `timeZone` nil follows the Mac's current zone.
    public init(path: String = "/usr/share/zoneinfo/zone.tab", timeZone: TimeZone? = nil) {
        self.path = path
        self.timeZone = timeZone
    }

    public func currentLocation() throws(TimeZoneLocationError) -> ZoneLocation? {
        let text: String
        do {
            text = try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw .unreadable(path: path, reason: error.localizedDescription)
        }
        return ZoneTab.parse(text)[(timeZone ?? TimeZone.current).identifier]
    }
}
