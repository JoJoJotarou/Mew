import AppKit
import Testing

@testable import DesignSystem

/// DESIGN.md's color rules, checked on the palette's values. A test process cannot take on an
/// Increase Contrast appearance (`NSAppearance(named:)` returns the plain one), so the variants
/// are checked as data and the appearance switch only for light and dark.
struct PaletteTests {
    /// The panel material, light and dark; Increase Contrast keeps it.
    static let lightMaterial = Palette.rgb(0xECECEC)
    static let darkMaterial = Palette.rgb(0x323232)

    @Test(arguments: Palette.Mark.allCases)
    func eachMarkReadsOnTheMaterial(_ mark: Palette.Mark) {
        let variants = mark.variants
        #expect(contrast(variants.light, on: Self.lightMaterial) >= 3)
        #expect(contrast(variants.dark, on: Self.darkMaterial) >= 3)
        // Increase Contrast holds marks to the HIG's text minimum, 4.5:1 up to 17 pt.
        #expect(contrast(variants.lightIncreased, on: Self.lightMaterial) >= 4.5)
        #expect(contrast(variants.darkIncreased, on: Self.darkMaterial) >= 4.5)
    }

    @Test(arguments: Palette.Mark.allCases)
    func eachMarkKeepsOneHueInEveryAppearance(_ mark: Palette.Mark) {
        let variants = mark.variants
        let hues = [variants.light, variants.dark, variants.lightIncreased, variants.darkIncreased]
            .map { hue(Palette.rgb($0)) }
        // A shift this small still reads as the same color; orange turning brick red is ~20°.
        #expect(hues.max()! - hues.min()! <= 8, "hues: \(hues)")
    }

    @Test func textOnAWarningOrCriticalFillReads() throws {
        // The ink keeps its light or dark value under Increase Contrast; the fill changes.
        for (ink, fill) in [(Palette.onWarning, Palette.Mark.warning), (Palette.onCritical, Palette.Mark.critical)] {
            let variants = fill.variants
            let (light, dark) = (try resolve(ink, in: .aqua), try resolve(ink, in: .darkAqua))
            for background in [variants.light, variants.lightIncreased] {
                #expect(contrast(light, Palette.rgb(background)) >= 3)
            }
            for background in [variants.dark, variants.darkIncreased] {
                #expect(contrast(dark, Palette.rgb(background)) >= 3)
            }
        }
    }

    /// Each public mark beside the variants it should carry, so a miswired one fails.
    static let published: [Palette.Mark: NSColor] = [
        .download: Palette.download, .upload: Palette.upload, .good: Palette.good, .fair: Palette.fair,
        .warning: Palette.warning, .critical: Palette.critical,
    ]

    @Test(arguments: Palette.Mark.allCases)
    func eachMarkFollowsLightAndDark(_ mark: Palette.Mark) throws {
        let color = try #require(Self.published[mark], "\(mark) has no public color in this list")
        #expect(try resolve(color, in: .aqua) == Palette.rgb(mark.variants.light))
        #expect(try resolve(color, in: .darkAqua) == Palette.rgb(mark.variants.dark))
    }

    @Test func heroSecondaryDimsTheLabel() throws {
        #expect(try resolve(Palette.heroSecondary, in: .aqua) == Palette.rgb(0x000000, alpha: 0.62))
        #expect(try resolve(Palette.heroSecondary, in: .darkAqua) == Palette.rgb(0xFFFFFF, alpha: 0.68))
    }

    @Test func onAccentFollowsThePersonsAccent() throws {
        let appearance = try #require(NSAppearance(named: .aqua))
        var accent: NSColor?
        appearance.performAsCurrentDrawingAppearance { accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) }
        let expected = Palette.ink(on: try #require(accent)).usingColorSpace(.sRGB)
        #expect(try resolve(Palette.onAccent, in: .aqua) == expected)
    }

    @Test func inkOnAnAccentStaysReadable() {
        let blue = Palette.rgb(0x007AFF)
        let yellow = Palette.rgb(0xFFCC00)
        #expect(Palette.ink(on: blue) == .white)
        #expect(Palette.ink(on: yellow) != .white, "white reads at 1.5:1 on yellow")
        #expect(contrast(Palette.ink(on: yellow), yellow) >= 3)
    }

    private func resolve(_ color: NSColor, in name: NSAppearance.Name) throws -> NSColor {
        let appearance = try #require(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
        return try #require(resolved)
    }

    private func contrast(_ hex: UInt32, on background: NSColor) -> CGFloat {
        contrast(Palette.rgb(hex), background)
    }

    private func contrast(_ first: NSColor, _ second: NSColor) -> CGFloat {
        let luminances = [Palette.relativeLuminance(first), Palette.relativeLuminance(second)].sorted()
        return (luminances[1] + 0.05) / (luminances[0] + 0.05)
    }

    /// The OKLCH hue in degrees (Björn Ottosson's OKLab).
    private func hue(_ color: NSColor) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let (red, green, blue) = (linear(color.redComponent), linear(color.greenComponent), linear(color.blueComponent))
        let long = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        let a = 1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short
        let b = 0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }
}
