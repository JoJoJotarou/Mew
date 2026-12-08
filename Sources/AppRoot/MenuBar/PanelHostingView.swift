import AppKit
import SwiftUI

/// Hosts a panel's SwiftUI content. The app is non-activating and only one panel is key at
/// a time, so the first click on the other panel must act immediately instead of only
/// making that window key.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
