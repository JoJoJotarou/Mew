import AppKit
import SwiftUI

// These colors mirror PanelTheme.swift.
nonisolated enum MainWindowColor {
    static let download = dynamic(light: 0x2F6FEB, dark: 0x4C8DFF)
    static let upload = dynamic(light: 0xE8692E, dark: 0xE8692E)
    static let good = dynamic(light: 0x1A8A4A, dark: 0x3FB950)
    static let fair = dynamic(light: 0xB86E00, dark: 0xE3B341)
    static let critical = dynamic(light: 0xD7372F, dark: 0xFF6B61)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return rgb(isDark ? dark : light)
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
