import CoreGraphics

/// The corner radii DESIGN.md's shapes table names.
///
/// Draw continuous (squircle) corners everywhere, as in `RoundedRectangle(cornerRadius:style:)`
/// with `.continuous`. A shape inside another takes the outer radius minus the inset, so the
/// curves stay concentric.
public enum Radius {
    /// The panel and every flyout.
    public static let panel: CGFloat = 22
    /// A row highlight, a segmented control's track, the search field and an inline button.
    public static let control: CGFloat = 8
    /// An icon button's wash behind its glyph.
    public static let iconButtonWash: CGFloat = 6
    /// A 16 pt badge.
    public static let badge: CGFloat = 4
}
