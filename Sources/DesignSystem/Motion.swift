import SwiftUI

/// The panel's timing, in the values DESIGN.md's motion rules name.
public enum Motion {
    /// Every expand and collapse: smooth, 0.25 s, no bounce, because an overshoot is cut off
    /// at the screen's height cap.
    public static let expand = Animation.smooth(duration: 0.25, extraBounce: 0)
    /// How long a row shows ✓ and "Copied" in place before the panel closes.
    public static let copyConfirmation: Duration = .milliseconds(800)
}
