import Foundation
import Testing

@testable import DesignSystem

struct ByteCountStyleTests {
    @Test(arguments: [
        (Int64(0), "0 B"),
        (999, "999 B"),
        (1_000, "1.0 KB"),
        (9_949, "9.9 KB"),
        (9_960, "10 KB"),
        (13_400, "13 KB"),
        (999_600, "1.0 MB"),
        (1_234_567, "1.2 MB"),
        (107_374_182_400, "107 GB"),
        (5_000_000_000_000_000, "5,000 TB"),
        (-5, "0 B"),
    ])
    func writesDecimalUnitsWithOneDecimalBelowTen(bytes: Int64, expected: String) {
        #expect(ByteCountStyle(locale: Locale(identifier: "en_US")).format(bytes) == expected)
    }

    @Test func numberFollowsTheLocaleAndTheUnitStaysEnglish() {
        #expect(ByteCountStyle(locale: Locale(identifier: "de_DE")).format(1_234_567) == "1,2 MB")
        #expect(ByteCountStyle(locale: Locale(identifier: "zh_Hans_CN")).format(512) == "512 B")
        let style: ByteCountStyle = .bytes
        #expect(style.locale(Locale(identifier: "de_DE")).format(1_234_567) == "1,2 MB")
    }

    @Test func speedPartsShareRoundingAndUnits() {
        let style = ByteCountStyle(locale: Locale(identifier: "en_US"))
        #expect(style.speedParts(0) == ("0", "B/s"))
        #expect(style.speedParts(999) == ("999", "B/s"))
        #expect(style.speedParts(1_000) == ("1.0", "KB/s"))
        #expect(style.speedParts(13_400) == ("13", "KB/s"))
        #expect(style.speedParts(1_234_567) == ("1.2", "MB/s"))
        #expect(style.formatSpeed(1_234_567) == "1.2 MB/s")
    }
}
