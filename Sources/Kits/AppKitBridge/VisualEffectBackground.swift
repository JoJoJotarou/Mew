import AppKit
import SwiftUI

/// An `NSVisualEffectView` that blurs what lies behind the window, always active: SwiftUI's
/// `Material` blends within the window and cannot pick the blending mode or state.
public struct VisualEffectBackground: NSViewRepresentable {
    private let material: NSVisualEffectView.Material

    public init(material: NSVisualEffectView.Material = .windowBackground) {
        self.material = material
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.blendingMode = .behindWindow
        nsView.state = .active
        nsView.material = material
    }
}
