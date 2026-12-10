import Foundation
import Testing

@testable import DesignSystem

struct ByteCountStyleTests {
    @Test(arguments: [
        (Int64(0), "0 B"),
        (1_023, "1,023 B"),
        (1_024, "1.0 KB"),
        (10_188, "9.9 KB"),
        (10_200, "10 KB"),
        (13_400, "13 KB"),
        (1_048_100, "1.0 MB"),
        (1_234_567, "1.2 MB"),
        (107_374_182_400, "100 GB"),
        (1_099_511_627_776, "1.0 TB"),
        (5_000_000_000_000_000, "4,547 TB"),
        (-5, "0 B"),
    ])
    func writesBinaryUnitsWithOneDecimalBelowTen(bytes: Int64, expected: String) {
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
        #expect(style.speedParts(1_023) == ("1,023", "B/s"))
        #expect(style.speedParts(1_024) == ("1.0", "KB/s"))
        #expect(style.speedParts(13_400) == ("13", "KB/s"))
        #expect(style.speedParts(1_234_567) == ("1.2", "MB/s"))
        #expect(style.formatSpeed(1_234_567) == "1.2 MB/s")
    }
}
