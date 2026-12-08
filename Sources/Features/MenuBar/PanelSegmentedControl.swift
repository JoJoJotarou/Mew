import DesignSystem
import SwiftUI

/// Compact segmented control with a sliding squircle thumb in the system accent, sized
/// for panel control rows (`Metrics.segmentedControlHeight`).
struct PanelSegmentedControl<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let accessibilityLabel: Text
    var isKeyboardFocused: Bool = false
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
                // PanelKeyboardNavigator owns panel keyboard focus; VoiceOver uses accessibilityRepresentation.
                .focusable(false)
            }
        }
        .padding(2)
        .frame(height: Metrics.segmentedControlHeight)
        .background(
            Color(nsColor: .tertiarySystemFill),
            in: .rect(cornerRadius: Radius.control, style: .continuous)
        )
        .overlay {
            FocusRingOverlay(
                shape: RoundedRectangle(cornerRadius: Radius.control, style: .continuous),
                isFocused: isKeyboardFocused
            )
        }
        .compositingGroup()
        .opacity(isEnabled ? 1 : 0.5)
        .animation(reduceMotion ? nil : Motion.expand, value: selection)
        .accessibilityRepresentation {
            Picker(selection: $selection) {
                ForEach(options, id: \.self) { option in
                    label(option).tag(option)
                }
            } label: {
                accessibilityLabel
            }
            .pickerStyle(.segmented)
        }
    }
}

private struct SegmentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
