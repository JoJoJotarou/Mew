import AppKit
import SwiftUI

/// The panel's sizes. Everything inside follows these; copy a token, never a number.
public enum PanelMetrics {
    /// The panel's own width; the window adds `shadowInsets` around it.
    public static let width: CGFloat = 360
    /// Room around the panel for its SwiftUI shadow; the window is this much larger.
    public static let shadowInsets = NSEdgeInsets(top: 4, left: 12, bottom: 16, right: 12)
    /// The closest the panel and its flyout come to the visible frame's sides and bottom.
    public static let screenMargin: CGFloat = 8
    /// Between the main panel and its flyout, shape to shape.
    public static let flyoutGap: CGFloat = 6
    /// The share of the screen's usable height the panel may take.
    static let heightFraction: CGFloat = 0.8

    /// The tallest the panel (and its flyout) may be on a screen: 80% of its usable height,
    /// and never more than the room below `panelTop` down to the margin. About 660pt on a
    /// 13" Mac, 950pt on a 24" one.
    public static func heightCap(visibleFrame: NSRect, panelTop: CGFloat) -> CGFloat {
        let room = max(panelTop - visibleFrame.minY - screenMargin, 0)
        return min((visibleFrame.height * heightFraction).rounded(.down), room)
    }
    public static let cornerRadius: CGFloat = 22
    /// Leading and trailing padding of every row and header.
    static let gutter: CGFloat = 16
    /// Every divider stops this far short of both side edges.
    static let dividerInset: CGFloat = gutter
    /// Row highlights sit this far in from the panel edge.
    static let highlightInset: CGFloat = 6
    /// Every one-line list row: groups, menu rows.
    static let rowHeight: CGFloat = 28
    /// A row of two lines, a name over a caption: a subscription entry, a node.
    static let twoLineRowHeight: CGFloat = 44
    static let firstLineHeight: CGFloat = 18
    static let captionHeight: CGFloat = 14
    static let lineSpacing: CGFloat = 2
    /// Above and below the two lines, inside the row.
    static let twoLineVerticalPadding = (twoLineRowHeight - firstLineHeight - lineSpacing - captionHeight) / 2
    static let rowCornerRadius: CGFloat = 8
    static let controlCornerRadius: CGFloat = 9
    /// Space above a section header and below a section's last row.
    static let sectionSpacing: CGFloat = 8
    /// The hero's fixed height across every chart style, mode and text treatment.
    static let heroHeight: CGFloat = 164
    /// Where the lower plot band starts, clear of the hero's text rows above it.
    static let heroPlotTop: CGFloat = 76
    /// A flyout beside the panel, narrower than the panel itself.
    public static let flyoutWidth: CGFloat = 320

    // The list row grammar (`ListRow`), left to right inside the gutters:
    // icon | title … value | latency | accessory.

    /// The leading column: a menu row's symbol or the selection mark; empty on group rows.
    static let iconColumn: CGFloat = 20
    /// SF Symbols keep a hair of room at their glyph's edge. A flyout's action rows, whose
    /// glyph goes to the column's leading edge, move it back by that hair so the ink starts
    /// on the gutter, level with the flyout's names.
    static let iconSidebearing: CGFloat = 1
    static let columnSpacing: CGFloat = 8
    /// Where a `ListRow`'s title starts, from the row's leading gutter. A flyout's node and
    /// subscription names start at the gutter itself (`FlyoutRow`).
    static let titleInset: CGFloat = iconColumn + columnSpacing
    /// "186 ms" or 超时, right-aligned, so delays line up across rows.
    static let latencyColumn: CGFloat = 46
    /// A chevron, a checkmark or nothing, reserved on every row.
    static let accessoryColumn: CGFloat = 12

    // A flyout's node and subscription rows (`FlyoutRow`): the two lines from the gutter,
    // then a status area ending at the trailing gutter.

    /// Between the pieces of a flyout row's status area.
    static let statusSpacing: CGFloat = 6
    /// The subscription flyout's leading column, from the gutter: each entry's usage ring
    /// and its actions' symbols, centred in the same width, so the names and the actions'
    /// titles start at the same x, `railWidth + columnSpacing` past the gutter.
    static let railWidth: CGFloat = 22
}

/// How the panel moves. One curve for every expand and collapse, with no bounce: at the
/// screen's cap an overshoot would be cut off by the window's edge.
enum PanelMotion {
    static let expand = Animation.smooth(duration: 0.25)
}

/// Colors as one dynamic `NSColor` each, so `swift test` renders them right (asset
/// catalogs are not compiled there). Upload and download keep their hue in every chart.
///
/// Light colors keep their dark twin's hue at 3:1 on the material, so a color means the same
/// in both appearances; the Increase Contrast variants bring text to 4.5:1, as the HIG allows.
///
/// `nonisolated`: SwiftUI resolves colors on its display-link thread while it animates
/// (`NSHostingView.renderFromAsyncDisplayLink`). Main-actor providers trap there.
nonisolated enum PanelColor {
    static let download = dynamic(
        light: 0x2F6FEB, dark: 0x4C8DFF, lightHC: 0x2463DE, darkHC: 0x5799FF)
    static let upload = dynamic(
        light: 0xDD5F21, dark: 0xE8692E, lightHC: 0xBD4100, darkHC: 0xF4743A)
    static let good = dynamic(light: 0x059B2F, dark: 0x3FB950, lightHC: 0x017B23, darkHC: 0x61D86E)
    static let fair = dynamic(light: 0xA87F04, dark: 0xE3B341, lightHC: 0x866404, darkHC: 0xE9B948)
    static let critical = dynamic(light: 0xF24541, dark: 0xFF6B61, lightHC: 0xCF1C22, darkHC: 0xFFAA9C)
    /// Text on an accent fill (`Color.accentColor`, the person's choice in System Settings):
    /// white, like a selected macOS menu item, unless the accent is too light for white
    /// to read (yellow, orange, green, dark-mode graphite); then near-black ink.
    static let onAccent = Color(
        nsColor: NSColor(name: nil) { appearance in
            var fill = NSColor.controlAccentColor
            appearance.performAsCurrentDrawingAppearance {
                fill = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor
            }
            let luminance = relativeLuminance(
                red: fill.redComponent, green: fill.greenComponent, blue: fill.blueComponent)
            return usesDarkInk(onLuminance: luminance) ? rgb(0x1D1D1F, alpha: 1) : .white
        }
    )
    /// A flyout's current pick: a soft wash of the system accent behind the row, and a
    /// touch stronger under the pointer (`selectionHovered`).
    static let selection = accentWash(isHovered: false)
    static let selectionHovered = accentWash(isHovered: true)

    /// The accent at `selectionAlpha`, worked out per appearance and accent.
    private static func accentWash(isHovered: Bool) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                var accent = NSColor.controlAccentColor
                appearance.performAsCurrentDrawingAppearance {
                    accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor
                }
                let alpha = selectionAlpha(
                    red: accent.redComponent, green: accent.greenComponent, blue: accent.blueComponent,
                    isDark: isDark, isHovered: isHovered)
                return accent.withAlphaComponent(alpha)
            }
        )
    }

    /// How opaque the selection wash is: 14% in light mode and 22% in dark, as on the blue
    /// accent, raised for an accent that would wash out at that strength, so every accent
    /// moves the panel's base as far as blue does. A pale accent (yellow, orange, green)
    /// barely darkens a light panel, and a dim one (purple) barely lights a dark one. A grey
    /// accent (graphite) has no hue to tell it from the grey hover, so it must outdo the
    /// hover's step in brightness instead. Under the pointer the wash grows by 40%.
    static func selectionAlpha(red: CGFloat, green: CGFloat, blue: CGFloat, isDark: Bool, isHovered: Bool)
        -> CGFloat
    {
        let accent = relativeLuminance(red: red, green: green, blue: blue)
        let isGrey = max(red, green, blue) - min(red, green, blue) < 0.08
        let base: CGFloat
        let step: CGFloat
        if isDark {
            base = 0.22
            step = abs(accent - darkBaseLuminance)
        } else {
            base = 0.14
            step = abs(lightBaseLuminance - accent)
        }
        let wanted = isDark ? (isGrey ? 0.10 : 0.05) : 0.10
        let alpha = min(max(base, wanted / max(step, 0.01)), 0.36)
        return isHovered ? min(alpha * 1.4, 0.5) : alpha
    }

    /// `solidBase`'s luminance in each appearance: what the wash is seen against.
    static let lightBaseLuminance = relativeLuminance(red: 0xF6 / 255, green: 0xF6 / 255, blue: 0xF7 / 255)
    static let darkBaseLuminance = relativeLuminance(red: 0x1E / 255, green: 0x1E / 255, blue: 0x21 / 255)

    /// Text on a `critical` fill: white in light mode, dark ink on the pale dark-mode red.
    static let onCritical = dynamic(light: 0xFFFFFF, dark: 0x3A0A07)
    /// Orange for what needs attention soon: a plan about to end, traffic nearly gone.
    static let warning = dynamic(light: 0xCB6D00, dark: 0xF2913F, lightHC: 0xA25501, darkHC: 0xFFAE5F)
    static let onWarning = dynamic(light: 0xFFFFFF, dark: 0x351802)

    static let solidBase = dynamic(light: 0xF6F6F7, dark: 0x1E1E21)
    static let gradientTop = dynamic(light: 0xFFFFFF, dark: 0x3A3A40)
    static let gradientBottom = dynamic(light: 0xDFE0E6, dark: 0x121214)

    /// Section dividers: the system separator, which stays vibrant on the panel's material
    /// and strengthens by itself under Increase Contrast.
    static let hairline = Color(nsColor: .separatorColor)
    /// The panel's outline, keeping a dark panel apart from a dark desktop: the system
    /// separator for the same reasons as `hairline`.
    static let border = Color(nsColor: .separatorColor)
    /// Hover and pressed rows, the segmented track, unlit dots: the system's tertiary fill,
    /// vibrant on the material and adapted to Increase Contrast.
    static let fill = Color(nsColor: .tertiarySystemFill)
    /// The stronger step of `fill`: the system's secondary fill, for the same reasons.
    static let fillStrong = Color(nsColor: .secondarySystemFill)
    /// The 1px light along the gradient material's top edge.
    static let topHighlight = dynamic(light: 0xFFFFFF, lightAlpha: 0.9, dark: 0xFFFFFF, darkAlpha: 0.14)
    /// Secondary text in the hero, strong enough to hold ≥ 4.5:1 over a faded chart;
    /// Increase Contrast asks for the label color, the system's own opaque secondary.
    static let heroSecondary = Color(
        nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: highContrastAppearances) {
            case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua:
                var ink = NSColor.labelColor
                appearance.performAsCurrentDrawingAppearance {
                    ink = NSColor.labelColor.usingColorSpace(.sRGB) ?? ink
                }
                return ink
            case .darkAqua:
                return rgb(0xFFFFFF, alpha: 0.68)
            default:
                return rgb(0x000000, alpha: 0.62)
            }
        }
    )

    /// White text below 3:1 against a fill (the WCAG floor for bold UI text) switches to dark ink.
    static func usesDarkInk(onLuminance luminance: CGFloat) -> Bool {
        (1.05 / (luminance + 0.05)) < 3
    }

    static func relativeLuminance(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGFloat {
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The four appearances the tokens resolve against; Increase Contrast picks its own
    /// hex where a normal one would wash out on the stronger contrast.
    private static let highContrastAppearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]

    private static func dynamic(
        light: UInt32,
        lightAlpha: CGFloat = 1,
        dark: UInt32,
        darkAlpha: CGFloat = 1,
        lightHC: UInt32? = nil,
        darkHC: UInt32? = nil
    ) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                switch appearance.bestMatch(from: highContrastAppearances) {
                case .accessibilityHighContrastAqua:
                    return lightHC.map { rgb($0, alpha: 1) } ?? rgb(light, alpha: lightAlpha)
                case .accessibilityHighContrastDarkAqua:
                    return darkHC.map { rgb($0, alpha: 1) } ?? rgb(dark, alpha: darkAlpha)
                case .darkAqua:
                    return rgb(dark, alpha: darkAlpha)
                default:
                    return rgb(light, alpha: lightAlpha)
                }
            }
        )
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// The panel's type ramp: system font throughout, digits monospaced where they tick.
enum PanelFont {
    static let heroTitleSize: CGFloat = 22
    static let heroTitle = Font.system(size: heroTitleSize, weight: .semibold)
    static let heroSpeed = Font.system(size: 13, weight: .medium).monospacedDigit()
    static let heroSpeedUnit = Font.system(size: 11)
    static let row = Font.system(size: 13)
    static let rowEmphasis = Font.system(size: 13, weight: .medium)
    static let detail = Font.system(size: 12)
    static let caption = Font.system(size: 11)
    static let latency = Font.system(size: 12).monospacedDigit()
}

extension Latency.Tone {
    var color: Color {
        switch self {
        case .fast: PanelColor.good
        case .fair: PanelColor.fair
        case .slow: PanelColor.warning
        case .failed: PanelColor.critical
        }
    }
}

extension SubscriptionAlert {
    var color: Color {
        switch self {
        case .warning: PanelColor.warning
        case .critical: PanelColor.critical
        }
    }
}
