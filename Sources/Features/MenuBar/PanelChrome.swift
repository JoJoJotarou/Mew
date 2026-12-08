import AppKit
import AppKitBridge
import DesignSystem
import SwiftUI

/// Named coordinate space covering the main panel's shape (excluding shadow padding).
enum PanelSurface {
    nonisolated static let coordinateSpace = "panel"
}

/// The panel's drop shadow, about as tight as a system menu's, drawn only outside the
/// squircle so the behind-window material blur is never darkened from behind.
///
/// When a flyout's window trims room on the side facing the main panel (`room`), the
/// shadow fades out across that room instead of ending in a hard band at the window edge.
struct PanelShadow: View {
    let shape: RoundedRectangle
    let isDark: Bool
    var room: EdgeInsets?

    /// Distance beyond the shape that the shadow reaches.
    static let reach: CGFloat = 12

    var body: some View {
        shape
            .fill(.black)
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.09), radius: 6, y: 3)
            .shadow(color: .black.opacity(isDark ? 0.40 : 0.06), radius: 0.5, y: 0.5)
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

    @ViewBuilder
    private func side(room: CGFloat?, fadesTo edge: HorizontalEdge) -> some View {
        if let room, room < Self.reach {
            LinearGradient(
                colors: [.black, .clear],
                startPoint: edge == .leading ? .trailing : .leading,
                endPoint: edge == .leading ? .leading : .trailing
            )
            .frame(width: max(room, 0))
            .padding(edge == .leading ? .leading : .trailing, -max(room, 0))
        } else {
            Rectangle()
                .frame(width: 20)
                .padding(edge == .leading ? .leading : .trailing, -20)
        }
    }
}

private struct PanelChromeModifier: ViewModifier {
    let room: EdgeInsets?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        content
            .background(VisualEffectBackground(material: .windowBackground))
            .overlay(
                shape
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
            .clipShape(shape)
            .background(PanelShadow(shape: shape, isDark: colorScheme == .dark, room: room))
    }
}

extension View {
    /// Applies the shared chrome for the main panel and every flyout: `.windowBackground`
    /// behind-window material, continuous `Radius.panel` clip, 0.5 pt `separatorColor`
    /// border, and tight menu-like shadow outside the shape.
    public func panelChrome(room: EdgeInsets? = nil) -> some View {
        modifier(PanelChromeModifier(room: room))
    }
}

/// An inset hairline divider matching `DESIGN.md` (`Metrics.dividerInset` on both edges).
struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .padding(.horizontal, Metrics.dividerInset)
    }
}

/// A menu-like row button highlight supporting hover, press, open-flyout, and keyboard focus.
struct PanelRowButtonStyle: ButtonStyle {
    var isOpen = false
    var isFocused = false
    var isHovered: Bool? = nil
    var rowHeight: CGFloat = Metrics.rowHeight

    func makeBody(configuration: Configuration) -> some View {
        RowHighlight(
            isPressed: configuration.isPressed,
            isOpen: isOpen,
            isFocused: isFocused,
            externalHover: isHovered,
            rowHeight: rowHeight
        ) {
            configuration.label
        }
    }
}

private struct RowHighlight<Content: View>: View {
    let isPressed: Bool
    let isOpen: Bool
    let isFocused: Bool
    let externalHover: Bool?
    let rowHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let hovered = externalHover ?? isHovered
        let showHighlight = isEnabled && (hovered || isPressed || isOpen || isFocused)
        let fillColor: Color =
            (isPressed || isOpen)
            ? Color(nsColor: .secondarySystemFill)
            : Color(nsColor: .tertiarySystemFill)

        let row =
            content
            .padding(.horizontal, Metrics.gutter)
            .frame(height: rowHeight)
            .contentShape(.rect)
            .background {
                if showHighlight {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(fillColor)
                        .padding(.horizontal, Metrics.rowHighlightInset)
                }
            }
            .opacity(isEnabled ? 1 : 0.5)
            .focusable(false)

        if externalHover == nil {
            row.onHover { isHovered = $0 }
        } else {
            row
        }
    }
}

/// Icon centered inside the leading `Metrics.iconColumn` slot of a panel row.
struct RowIcon: View {
    let systemName: String
    var color: Color = .secondary
    var columnWidth: CGFloat = Metrics.iconColumn

    var body: some View {
        Image(systemName: systemName)
            .font(Typography.row)
            .foregroundStyle(color)
            .frame(width: columnWidth, alignment: .center)
    }
}

/// Trailing disclosure chevron indicating a row opens a flyout.
struct DisclosureChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(Typography.smallMark)
            .foregroundStyle(.tertiary)
            .frame(width: Metrics.accessoryColumn, alignment: .trailing)
    }
}

/// Accent-independent high-contrast keyboard focus ring matching `NSColor.keyboardFocusIndicatorColor`
/// with a subtle contrasting hairline so focus stays legible under every macOS accent color.
struct FocusRingOverlay<S: InsettableShape>: View {
    let shape: S
    let isFocused: Bool

    var body: some View {
        if isFocused {
            ZStack {
                shape
                    .strokeBorder(Color(nsColor: .labelColor).opacity(0.28), lineWidth: 2.5)
                shape
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 1.5)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Compact 20x20 icon button with `Radius.iconButtonWash` hover background.
struct PanelIconButton: View {
    let systemName: String
    let label: Text
    let tooltip: Text
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Typography.iconButtonGlyph)
                .foregroundStyle(.secondary)
                .frame(width: Metrics.iconButton, height: Metrics.iconButton)
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: Radius.iconButtonWash, style: .continuous)
                            .fill(Color(nsColor: .secondarySystemFill))
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(tooltip)
    }
}
