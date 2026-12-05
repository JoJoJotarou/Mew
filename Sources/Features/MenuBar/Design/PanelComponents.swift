import SwiftUI

/// A divider between sections; never a box around one. It stops `dividerInset` short of
/// both side edges, like every divider in the panel.
struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(PanelColor.hairline)
            .frame(height: 1)
            .padding(.horizontal, PanelMetrics.dividerInset)
    }
}

/// Every tappable row: full width, a squircle highlight inset from the panel edge on
/// hover and press, like a menu item. `isOpen` keeps the pressed highlight on while the
/// row's flyout is showing, like a menu item whose submenu is open. `isHovered` overrides
/// the row's own hover tracking when an enclosing view tracks the row and an overlaid
/// control together. `isSelected` marks a flyout's current pick: the same shape stays on
/// in the system accent's soft wash (`PanelColor.selection`), a touch stronger under the
/// pointer, instead of the grey.
struct PanelRowButtonStyle: ButtonStyle {
    var isOpen = false
    var isHovered: Bool?
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        RowHighlight(
            isPressed: configuration.isPressed, isOpen: isOpen, isSelected: isSelected, externalHover: isHovered
        ) {
            configuration.label
        }
    }
}

private struct RowHighlight<Content: View>: View {
    let isPressed: Bool
    let isOpen: Bool
    let isSelected: Bool
    let externalHover: Bool?
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let hovered = externalHover ?? isHovered
        let isActive = hovered || isPressed || isOpen
        let showsSelection = isEnabled && isSelected
        let showsHighlight = isEnabled && (isActive || isSelected)
        let row =
            content
            .padding(.horizontal, PanelMetrics.gutter)
            .contentShape(.rect)
            .background {
                if showsHighlight {
                    RoundedRectangle(cornerRadius: PanelMetrics.rowCornerRadius, style: .continuous)
                        .fill(
                            showsSelection
                                ? (isActive ? PanelColor.selectionHovered : PanelColor.selection)
                                : (isPressed || isOpen ? PanelColor.fillStrong : PanelColor.fill)
                        )
                        .padding(.horizontal, PanelMetrics.highlightInset)
                }
            }
            .focusable(false)
        if externalHover == nil {
            row.onHover { isHovered = $0 }
        } else {
            row
        }
    }
}

/// A small text button with a squircle wash, for actions inside a row (更新, 打开设置).
struct PanelInlineButtonStyle: ButtonStyle {
    var tint: Color = .accentColor
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isProminent ? Color.white : tint)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(
                isProminent ? tint : tint.opacity(0.13),
                in: .rect(cornerRadius: 7, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.rect(cornerRadius: 7, style: .continuous))
    }
}

/// A compact segmented control with a sliding squircle thumb in the system accent, 24pt
/// tall to sit in a list row; no native menu. The caller sets its width; the segments
/// share it equally.
struct PanelSegmentedControl<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> Text
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { selection = option }
                } label: {
                    label(option)
                        .font(.system(size: 12, weight: selection == option ? .semibold : .regular))
                        .foregroundStyle(selection == option ? PanelColor.onAccent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: PanelMetrics.controlCornerRadius - 2, style: .continuous)
                                    .fill(Color.accentColor)
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(2)
        .background(PanelColor.fill, in: .rect(cornerRadius: PanelMetrics.controlCornerRadius, style: .continuous))
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// Says a row opens a flyout, like a menu item with a submenu.
struct DisclosureChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(width: 12)
    }
}

/// A capsule of short status beside a row's title: the available version on 检查更新…,
/// a subscription's state. One shape and type everywhere; the tone picks the fill.
struct PanelBadge: View {
    enum Tone {
        /// Mew's own news, in the system accent: an update.
        case accent
        /// Something failed.
        case critical
        /// Something needs attention soon.
        case warning
    }

    let text: Text
    let tone: Tone

    var body: some View {
        text
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(fill, in: .capsule)
            .fixedSize()
    }

    private var fill: Color {
        switch tone {
        case .accent: Color.accentColor
        case .critical: PanelColor.critical
        case .warning: PanelColor.warning
        }
    }

    private var ink: Color {
        switch tone {
        case .accent: PanelColor.onAccent
        case .critical: PanelColor.onCritical
        case .warning: PanelColor.onWarning
        }
    }
}

/// A small spinner for work under way, sized to sit in a row's text.
struct SmallSpinner: View {
    var label = Text("Updating…", bundle: .module)

    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .accessibilityLabel(label)
    }
}

/// A small borderless icon button, washed while under the pointer: the ↻ on a hovered
/// subscription, the bolt on a hovered node, the buttons beside a flyout's search field.
/// While `isBusy` it shows the spinner and takes no click. Its tooltip is its label
/// unless `tooltip` says more.
struct RowActionButton: View {
    let label: Text
    var tooltip: Text?
    var isBusy = false
    let action: () -> Void
    private let glyph: AnyView
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    static let size: CGFloat = 20
    /// How far its wash reaches past the trailing text edge, so the glyph lines up with it.
    static let outset: CGFloat = 4

    init(
        systemName: String, label: Text, tooltip: Text? = nil, isBusy: Bool = false, action: @escaping () -> Void
    ) {
        self.init(label: label, tooltip: tooltip, isBusy: isBusy, action: action) { Image(systemName: systemName) }
    }

    /// A drawn glyph, for an icon no SF Symbol shows; it takes the button's font and colour.
    init(
        label: Text, tooltip: Text? = nil, isBusy: Bool = false, action: @escaping () -> Void,
        @ViewBuilder glyph: () -> some View
    ) {
        self.label = label
        self.tooltip = tooltip
        self.isBusy = isBusy
        self.action = action
        self.glyph = AnyView(glyph())
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isBusy {
                    SmallSpinner(label: label)
                } else {
                    glyph
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: Self.size, height: Self.size)
            .background {
                if isHovered && !isBusy {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PanelColor.fillStrong)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(isBusy)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(tooltip ?? label)
    }
}

/// "A" over "Z" beside a down arrow: sorted by name. Drawn because the SF Symbols with
/// letters (`textformat.abc`, `abc`) are localized and show 甲乙丙 in Chinese; verbatim
/// Latin letters never change with the locale. Sized to sit with 11pt symbols.
struct AlphabeticalSortGlyph: View {
    var body: some View {
        HStack(spacing: 1) {
            VStack(spacing: -1.5) {
                Text(verbatim: "A")
                Text(verbatim: "Z")
            }
            .font(.system(size: 7, weight: .bold))
            Image(systemName: "arrow.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .fixedSize()
    }
}

/// A plain SF Symbol in the icon column, for rows that are actions or controls.
struct RowIcon: View {
    let systemName: String
    var color: Color = .secondary
    /// In a flyout's action rows the glyph sits at the column's leading edge, so its ink
    /// is level with the names of the flyout's two-line rows, which have no column before
    /// them; on the panel's own rows it is centred in the column instead.
    var leadsTheColumn = false
    /// The subscription flyout's actions centre theirs in its rail (`PanelMetrics.railWidth`).
    var columnWidth = PanelMetrics.iconColumn

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13))
            .foregroundStyle(color)
            .frame(width: columnWidth, alignment: leadsTheColumn ? .leading : .center)
            .offset(x: leadsTheColumn ? -PanelMetrics.iconSidebearing : 0)
    }
}

/// A node row's selection bar: a short 3pt fully rounded accent bar inside the
/// row's highlight, centred on the row and, across, centred between the highlight's
/// leading edge (`PanelMetrics.highlightInset`) and the ink after it (`contentStart`), so
/// the room on its two sides is equal. The row places it in a `.leading` overlay, so it
/// takes no room and nothing in the row moves for it.
struct FlyoutSelectionBar: View {
    let height: CGFloat
    /// Where the ink after the bar starts, from the row's leading edge.
    let contentStart: CGFloat

    static let rowHeight: CGFloat = 14
    static let width: CGFloat = 3

    /// The bar's leading edge, from the row's.
    static func leading(before contentStart: CGFloat) -> CGFloat {
        (PanelMetrics.highlightInset + contentStart - width) / 2
    }

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor)
            .frame(width: Self.width, height: height)
            .padding(.leading, Self.leading(before: contentStart))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
