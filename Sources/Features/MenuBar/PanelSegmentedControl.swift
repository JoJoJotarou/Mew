import DesignSystem
import SwiftUI

/// Compact segmented control with a sliding squircle thumb in the system accent, sized
/// for panel control rows (`Metrics.segmentedControlHeight`).
struct PanelSegmentedControl<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let accessibilityLabel: Text
    let label: (Value) -> Text

    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    label(option)
                        .font(isSelected ? Typography.segmentSelected : Typography.segment)
                        .foregroundStyle(isSelected ? Color(nsColor: Palette.onAccent) : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: Radius.control - 2, style: .continuous)
                                    .fill(Color.accentColor)
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(SegmentButtonStyle())
                // PanelKeyboardNavigator owns panel keyboard focus; VoiceOver uses accessibilityAdjustableAction.
                .focusable(false)
            }
        }
        .padding(2)
        .frame(height: Metrics.segmentedControlHeight)
        .background(
            Color(nsColor: .tertiarySystemFill),
            in: .rect(cornerRadius: Radius.control, style: .continuous)
        )
        .compositingGroup()
        .opacity(isEnabled ? 1 : 0.5)
        .animation(reduceMotion ? nil : Motion.expand, value: selection)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(label(selection))
        .accessibilityAdjustableAction { direction in
            guard isEnabled, let currentIndex = options.firstIndex(of: selection) else { return }
            let nextIndex: Int =
                switch direction {
                case .increment:
                    options.index(after: currentIndex)
                case .decrement:
                    options.index(before: currentIndex)
                @unknown default:
                    currentIndex
                }
            guard options.indices.contains(nextIndex) else { return }
            selection = options[nextIndex]
        }
    }
}

private struct SegmentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
