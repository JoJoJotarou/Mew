import SwiftUI

/// The panel's and its flyouts' type, in the sizes and weights DESIGN.md's table names.
///
/// Only for the panel and the flyouts; the main window and Settings use the system text styles.
public enum Typography {
    /// The hero title: where traffic exits.
    public static let heroTitle: Font = .system(size: 22, weight: .semibold)
    /// The hero's alert title: the core stopped, or a port is in use.
    public static let heroAlertTitle: Font = .system(size: 19, weight: .semibold)
    /// The hero's status line.
    public static let heroStatus: Font = .system(size: 12, weight: .medium)
    /// The hero's speed number, monospaced so a ticking number never shifts.
    public static let heroSpeed: Font = .system(size: 13, weight: .medium).monospacedDigit()
    /// The speed's unit, smaller and dimmer than its number.
    public static let heroSpeedUnit: Font = .system(size: 11, weight: .regular)
    /// The hero's speed-direction arrow.
    public static let heroSpeedArrow: Font = .system(size: 10, weight: .bold)
    /// A row's title and icon.
    public static let row: Font = .system(size: 13, weight: .regular)
    /// A row's emphasized title.
    public static let rowEmphasis: Font = .system(size: 13, weight: .medium)
    /// A segmented control's segment.
    public static let segment: Font = .system(size: 12, weight: .regular)
    /// A segmented control's selected segment.
    public static let segmentSelected: Font = .system(size: 12, weight: .semibold)
    /// An inline button's title.
    public static let inlineButton: Font = .system(size: 12, weight: .medium)
    /// A row's detail text.
    public static let detail: Font = .system(size: 12, weight: .regular)
    /// A row's delay, monospaced so the numbers line up across rows.
    public static let delay: Font = .system(size: 12, weight: .regular).monospacedDigit()
    /// Caption text, such as a two-line row's second line.
    public static let caption: Font = .system(size: 11, weight: .regular)
    /// A badge's text, monospaced so a version or a size never shifts.
    public static let badge: Font = .system(size: 11, weight: .semibold).monospacedDigit()
    /// A small mark: a chevron or a group-type letter.
    public static let smallMark: Font = .system(size: 10, weight: .semibold)
    /// The glyph inside an icon button.
    public static let iconButtonGlyph: Font = .system(size: 11, weight: .semibold)
}
