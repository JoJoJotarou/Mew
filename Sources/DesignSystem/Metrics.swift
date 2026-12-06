import CoreGraphics

/// The panel's and its flyouts' sizes, in the points DESIGN.md's layout table names.
public enum Metrics {
    /// The panel's width.
    public static let panelWidth: CGFloat = 360
    /// A flyout's width.
    public static let flyoutWidth: CGFloat = 320
    /// The gap between the panel and a flyout opened beside it.
    public static let flyoutGap: CGFloat = 6
    /// The panel's and a flyout's height cap, as a fraction of the screen's visible height.
    public static let heightCapFraction: CGFloat = 0.8
    /// The distance the panel and a flyout keep from the screen's edges.
    public static let screenMargin: CGFloat = 8
    /// A row's leading and trailing padding.
    public static let gutter: CGFloat = 16
    /// A one-line row's height.
    public static let rowHeight: CGFloat = 28
    /// A two-line row's height: first line, line spacing and caption.
    public static let twoLineRowHeight: CGFloat = 44
    /// A two-line row's first line.
    public static let firstLineHeight: CGFloat = 18
    /// The space between a row's first line and its caption.
    public static let lineSpacing: CGFloat = 2
    /// A two-line row's caption.
    public static let captionHeight: CGFloat = 14
    /// How far a row's highlight sits in from the panel's edge.
    public static let rowHighlightInset: CGFloat = 6
    /// The space above a section's header and below its last row.
    public static let sectionSpacing: CGFloat = 8
    /// The hero's height, the same in every mode and chart style.
    public static let heroHeight: CGFloat = 164
    /// A row's icon column.
    public static let iconColumn: CGFloat = 20
    /// The space between a row's columns.
    public static let columnSpacing: CGFloat = 8
    /// A row's delay column, right-aligned.
    public static let delayColumn: CGFloat = 46
    /// A row's accessory column, the chevron at its trailing end.
    public static let accessoryColumn: CGFloat = 12
    /// An icon button's width and height.
    public static let iconButton: CGFloat = 20
    /// A segmented control's width.
    public static let segmentedControlWidth: CGFloat = 168
    /// A segmented control's height.
    public static let segmentedControlHeight: CGFloat = 24
    /// The search field's height.
    public static let searchFieldHeight: CGFloat = 26
    /// The status dot's diameter.
    public static let statusDot: CGFloat = 7
    /// A badge's width and height.
    public static let badgeSize: CGFloat = 16
    /// How far a divider is inset from both side edges.
    public static let dividerInset: CGFloat = 16
}
