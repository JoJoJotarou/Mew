import AppKitBridge
import SwiftUI

/// The panel's surface for each material, clipped to the squircle by the caller. Every
/// material is anchored to the panel's top and never stretched: a point keeps its color
/// while the panel grows or shrinks below it.
struct PanelBackground: View {
    let material: PanelMaterial

    var body: some View {
        switch material {
        case .solid:
            PanelColor.solidBase
        case .frosted:
            // 72% of the solid color over a behind-window blur: the desktop's colors wash
            // through, its shapes never do. Over a plain white window it looks solid.
            ZStack {
                VisualEffectBackground(material: .menu)
                PanelColor.solidBase.opacity(0.72)
            }
        case .gradient:
            // Over `gradientLength`; a taller panel holds the bottom color below that.
            GeometryReader { proxy in
                LinearGradient(
                    colors: [PanelColor.gradientTop, PanelColor.gradientBottom],
                    startPoint: point(0, in: proxy.size.height),
                    endPoint: point(Self.gradientLength, in: proxy.size.height)
                )
            }
        case .tinted:
            ZStack {
                // The system accent washes the solid base and pools under the hero, fading
                // out by mid-panel.
                PanelColor.solidBase
                Color.accentColor.opacity(0.06)
                GeometryReader { proxy in
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0)],
                        startPoint: point(0, in: proxy.size.height),
                        endPoint: point(Self.gradientLength / 2, in: proxy.size.height)
                    )
                }
            }
        }
    }

    /// How far down the panel the gradient and the tint's pool run, from its top: fixed,
    /// so a point keeps its color whatever the panel's height or the screen's cap.
    static let gradientLength: CGFloat = 600

    /// The point `y` below the panel's top, in this view's unit space.
    private func point(_ y: CGFloat, in height: CGFloat) -> UnitPoint {
        UnitPoint(x: 0.5, y: y / max(height, 1))
    }
}

/// The panel's outline, plus the gradient material's 1px light along the top edge.
struct PanelEdge: View {
    let material: PanelMaterial

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.cornerRadius, style: .continuous)
        ZStack {
            shape.strokeBorder(PanelColor.border, lineWidth: 0.5)
            if material == .gradient {
                shape
                    .strokeBorder(PanelColor.topHighlight, lineWidth: 1)
                    .mask(
                        LinearGradient(
                            stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .padding(0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The panel's own frame, where its parts and the rows that open flyouts are measured.
enum PanelSurface {
    nonisolated static let coordinateSpace = "panel"
}

/// The panel's drop shadow, about as tight as a system menu's, drawn only outside the
/// shape so a frosted panel's blur is not darkened from behind. It must stay inside
/// `PanelMetrics.shadowInsets`.
struct PanelShadow: View {
    let shape: RoundedRectangle
    let isDark: Bool

    var body: some View {
        shape
            .fill(.black)
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.09), radius: 6, y: 3)
            .shadow(color: .black.opacity(isDark ? 0.4 : 0.06), radius: 0.5, y: 0.5)
            .mask {
                Rectangle()
                    .padding(-20)
                    .overlay(shape.blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

extension View {
    /// The surface every panel window shows, the main panel and its flyout alike: the
    /// material, its outline, the squircle and the shadow outside it.
    func panelChrome(material: PanelMaterial, isDark: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.cornerRadius, style: .continuous)
        return background(PanelBackground(material: material))
            .overlay(PanelEdge(material: material))
            .clipShape(shape)
            .background(PanelShadow(shape: shape, isDark: isDark))
    }
}
