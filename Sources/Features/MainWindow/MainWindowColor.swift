import AppKit
import SwiftUI

// These colors mirror PanelTheme.swift.
nonisolated enum MainWindowColor {
    static let download = dynamic(light: 0x2F6FEB, dark: 0x4C8DFF, lightHC: 0x2463DE, darkHC: 0x5799FF)
    static let upload = dynamic(light: 0xDD5F21, dark: 0xE8692E, lightHC: 0xBD4100, darkHC: 0xF4743A)
    static let good = dynamic(light: 0x007A3B, dark: 0x3FB950, lightHC: 0x005B1E, darkHC: 0x61D86E)
    static let fair = dynamic(light: 0x836503, dark: 0xE3B341, lightHC: 0x624B02, darkHC: 0xE9B948)
    static let critical = dynamic(light: 0xCA2823, dark: 0xFF6B61, lightHC: 0xA10000, darkHC: 0xFFAA9C)

    /// The four appearances the tokens resolve against; Increase Contrast picks its own
    /// hex where a normal one would wash out on the stronger contrast.
    private static let highContrastAppearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ]

    private static func dynamic(light: UInt32, dark: UInt32, lightHC: UInt32? = nil, darkHC: UInt32? = nil)
        -> Color
    {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                switch appearance.bestMatch(from: highContrastAppearances) {
                case .accessibilityHighContrastAqua:
                    rgb(lightHC ?? light)
                case .accessibilityHighContrastDarkAqua:
                    rgb(darkHC ?? dark)
                case .darkAqua:
                    rgb(dark)
                default:
                    rgb(light)
                }
            })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
