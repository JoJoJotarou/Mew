import AppKit
import SwiftUI

/// Hosts a panel's SwiftUI content. The app is never active and only one of its two
/// panels is key at a time, so the first click on the other one must act at once instead
/// of only making it key.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
