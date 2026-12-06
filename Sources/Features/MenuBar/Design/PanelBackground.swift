import AppKitBridge
import SwiftUI

/// The panel's surface for each material, clipped to the squircle by the caller. Every
/// material is anchored to the panel's top and never stretched: a point keeps its color
/// while the panel grows or shrinks below it.
struct PanelBackground: View {
    let material: PanelMaterial
    let systemMaterial: SystemPanelMaterial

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
        case .system:
            // Nothing over the blur: the bare macOS material, to compare against Mew's own.
            VisualEffectBackground(material: systemMaterial.visualEffectMaterial)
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
///
/// A side whose window room (`room`) is narrower than the shadow's `reach` (a flyout's
/// side facing the main panel, which stops at the gap) fades the shadow out across that
/// room: cut off by the window's edge instead, it would end in a hard dark band wherever
/// the flyout hangs below the main panel.
struct PanelShadow: View {
    let shape: RoundedRectangle
    let isDark: Bool
    var room: EdgeInsets?

    /// How far past the shape the shadow still shows.
    static let reach: CGFloat = 12

    var body: some View {
        shape
            .fill(.black)
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.09), radius: 6, y: 3)
            .shadow(color: .black.opacity(isDark ? 0.4 : 0.06), radius: 0.5, y: 0.5)
            .mask {
                HStack(spacing: 0) {
                    side(room: room?.leading, fadesTo: .leading)
                    Rectangle()
                    side(room: room?.trailing, fadesTo: .trailing)
                }
                .padding(.vertical, -20)
                .overlay(shape.blendMode(.destinationOut))
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }

    /// The mask beside the shape: whole as far as the shadow reaches, or fading to clear
    /// at the edge of a narrower room.
    @ViewBuilder private func side(room: CGFloat?, fadesTo edge: HorizontalEdge) -> some View {
        if let room, room < Self.reach {
            LinearGradient(
                colors: [.black, .clear], startPoint: edge == .leading ? .trailing : .leading,
                endPoint: edge == .leading ? .leading : .trailing
            )
            .frame(width: room)
            .padding(edge == .leading ? .leading : .trailing, -room)
        } else {
            Rectangle()
                .frame(width: 20)
                .padding(edge == .leading ? .leading : .trailing, -20)
        }
    }
}

extension View {
    /// The surface every panel window shows, the main panel and its flyout alike: the
    /// material, its outline, the squircle and the shadow outside it. `room` is the
    /// window's room beside the shape, when a side may be too narrow for the shadow.
    func panelChrome(
        material: PanelMaterial, systemMaterial: SystemPanelMaterial, isDark: Bool,
        room: EdgeInsets? = nil
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.cornerRadius, style: .continuous)
        return background(PanelBackground(material: material, systemMaterial: systemMaterial))
            .overlay(PanelEdge(material: material))
            .clipShape(shape)
            .background(PanelShadow(shape: shape, isDark: isDark, room: room))
    }
}

extension SystemPanelMaterial {
    fileprivate var visualEffectMaterial: NSVisualEffectView.Material {
        switch self {
        case .menu: .menu
        case .popover: .popover
        case .hudWindow: .hudWindow
        case .sidebar: .sidebar
        case .sheet: .sheet
        case .windowBackground: .windowBackground
        case .underWindowBackground: .underWindowBackground
        case .underPageBackground: .underPageBackground
        case .contentBackground: .contentBackground
        case .headerView: .headerView
        case .titlebar: .titlebar
        case .selection: .selection
        case .toolTip: .toolTip
        case .fullScreenUI: .fullScreenUI
        }
    }
}
