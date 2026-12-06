import AppKit

/// Mew's own colors, only for the roles DESIGN.md names; everything else uses a system color.
///
/// Each is one dynamic `NSColor` with a light, a dark and two Increase Contrast variants,
/// defined here once, because `swift test` does not compile asset catalogs and a copied
/// palette drifts. SwiftUI reads one as `Color(nsColor: Palette.download)`.
///
/// The providers run on whatever thread resolves the color (SwiftUI resolves on its display-link
/// thread while it animates), so they read nothing but the appearance they are given.
public enum Palette {
    /// The ↓ glyph and download chart marks.
    public static let download = Mark.download.variants.color
    /// The ↑ glyph and upload chart marks.
    public static let upload = Mark.upload.variants.color
    /// A delay under 150 ms, the running dot, DIRECT as an outcome.
    public static let good = Mark.good.variants.color
    /// A delay of 150–299 ms.
    public static let fair = Mark.fair.variants.color
    /// A delay of 300–599 ms, a plan near its end or quota.
    public static let warning = Mark.warning.variants.color
    /// A delay of 600 ms or more, a timeout, REJECT as an outcome, failures, the stopped dot.
    public static let critical = Mark.critical.variants.color
    /// Text on a warning fill: white in light, `#351802` in dark, either way under Increase Contrast.
    public static let onWarning = Variants(
        light: 0xFFFFFF, dark: 0x351802, lightIncreased: 0xFFFFFF, darkIncreased: 0x351802
    ).color
    /// Text on a critical fill: white in light, `#3A0A07` in dark, either way under Increase Contrast.
    public static let onCritical = Variants(
        light: 0xFFFFFF, dark: 0x3A0A07, lightIncreased: 0xFFFFFF, darkIncreased: 0x3A0A07
    ).color

    /// Secondary hero text over the chart: black at 62% in light, white at 68% in dark, and
    /// `labelColor` under Increase Contrast.
    public static let heroSecondary = NSColor(name: nil) { appearance in
        // labelColor resolves only in the appearance that is current while drawing.
        var ink = rgb(0x000000, alpha: 0.62)
        appearance.performAsCurrentDrawingAppearance {
            switch appearance.bestMatch(from: Palette.appearances) {
            case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua:
                ink = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            case .darkAqua: ink = rgb(0xFFFFFF, alpha: 0.68)
            default: break
            }
        }
        return ink
    }

    /// Text on the person's accent color: white, like macOS's own selected controls, or
    /// `#1D1D1F` where white falls below 3:1 on that accent (yellow, orange, green).
    public static let onAccent = NSColor(name: nil) { appearance in
        // White, macOS's own ink on the accent, stands if the accent has no sRGB form.
        var ink = NSColor.white
        appearance.performAsCurrentDrawingAppearance {
            if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                ink = Palette.ink(on: accent)
            }
        }
        return ink
    }

    /// The colors drawn straight on the panel material: glyphs, chart marks, delays and alerts.
    /// Each holds 3:1 on the material, and its Increase Contrast variants 4.5:1.
    enum Mark: CaseIterable {
        case download, upload, good, fair, warning, critical

        var variants: Variants {
            switch self {
            case .download: Variants(light: 0x2F6FEB, dark: 0x4C8DFF, lightIncreased: 0x2463DE, darkIncreased: 0x5799FF)
            case .upload: Variants(light: 0xDD5F21, dark: 0xE8692E, lightIncreased: 0xBD4100, darkIncreased: 0xF4743A)
            case .good: Variants(light: 0x059B2F, dark: 0x3FB950, lightIncreased: 0x017B23, darkIncreased: 0x61D86E)
            case .fair: Variants(light: 0xA87F04, dark: 0xE3B341, lightIncreased: 0x866404, darkIncreased: 0xE9B948)
            case .warning: Variants(light: 0xCB6D00, dark: 0xF2913F, lightIncreased: 0xA25501, darkIncreased: 0xFFAE5F)
            case .critical: Variants(light: 0xF24541, dark: 0xFF6B61, lightIncreased: 0xCF1C22, darkIncreased: 0xFFAA9C)
            }
        }
    }

    /// One color's sRGB hex in each appearance; the Increase Contrast ones are `…Increased`.
    struct Variants {
        let light: UInt32
        let dark: UInt32
        let lightIncreased: UInt32
        let darkIncreased: UInt32

        var color: NSColor {
            NSColor(name: nil) { [self] appearance in
                switch appearance.bestMatch(from: Palette.appearances) {
                case .accessibilityHighContrastAqua: rgb(lightIncreased)
                case .accessibilityHighContrastDarkAqua: rgb(darkIncreased)
                case .darkAqua: rgb(dark)
                default: rgb(light)
                }
            }
        }
    }

    /// White, unless white falls below 3:1 on `fill`, an sRGB color; then `#1D1D1F`.
    static func ink(on fill: NSColor) -> NSColor {
        let whiteContrast = 1.05 / (relativeLuminance(fill) + 0.05)
        return whiteContrast < 3 ? rgb(0x1D1D1F) : .white
    }

    /// WCAG relative luminance of an sRGB color.
    static func relativeLuminance(_ color: NSColor) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static let appearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]
}
