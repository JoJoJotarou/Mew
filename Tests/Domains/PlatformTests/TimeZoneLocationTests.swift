import Foundation
import Platform
import PlatformLive
import Testing

/// 本机 on the hero's map: the system's zone.tab, parsed, and the Mac's zone looked up in it.
struct TimeZoneLocationTests {
    @Test func parsesZoneTabLines() throws {
        let text = """
            # tzdb zone descriptions
            CN\t+3114+12128\tAsia/Shanghai\tBeijing Time
            US\t+404251-0740023\tAmerica/New_York\tEastern (most areas)
            KE\t-0117+03649\tAfrica/Nairobi
            XX\tnot-a-point\tBroken/Line
            """
        let table = ZoneTab.parse(text)
        #expect(table.count == 3)
        let shanghai = try #require(table["Asia/Shanghai"])
        #expect(abs(shanghai.longitude - 121.4667) < 0.01 && abs(shanghai.latitude - 31.2333) < 0.01)
        let newYork = try #require(table["America/New_York"])
        #expect(abs(newYork.longitude - -74.0064) < 0.01 && abs(newYork.latitude - 40.7142) < 0.01)
        let nairobi = try #require(table["Africa/Nairobi"])
        #expect(nairobi.latitude < 0)
    }

    /// The real file that ships with macOS.
    @Test func readsTheSystemTable() throws {
        let service = LiveTimeZoneLocationService(timeZone: TimeZone(identifier: "Asia/Tokyo"))
        let tokyo = try #require(try service.currentLocation())
        #expect(abs(tokyo.longitude - 139.7) < 0.5 && abs(tokyo.latitude - 35.7) < 0.5)
        let utc = LiveTimeZoneLocationService(timeZone: TimeZone(secondsFromGMT: 0))
        #expect(try utc.currentLocation() == nil)
    }

    @Test func aMissingTableIsAnError() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let service = LiveTimeZoneLocationService(path: directory.appending(path: "zone.tab").path)
        #expect(throws: TimeZoneLocationError.self) { try service.currentLocation() }
    }
}
