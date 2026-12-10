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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let selectedIndex = options.firstIndex(of: selection)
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
                        .contentShape(.rect)
                }
                .buttonStyle(SegmentButtonStyle())
                // PanelKeyboardNavigator owns panel keyboard focus; VoiceOver uses accessibilityRepresentation.
                .focusable(false)
            }
        }
        .background {
            GeometryReader { proxy in
                let count = max(options.count, 1)
                let segmentWidth = proxy.size.width / CGFloat(count)
                let indexOffset = CGFloat(selectedIndex ?? 0) * segmentWidth
                RoundedRectangle(cornerRadius: Radius.control - 2, style: .continuous)
                    .fill(Color.accentColor)
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                    .frame(width: segmentWidth, height: proxy.size.height)
                    .offset(x: indexOffset)
                    .opacity(selectedIndex == nil ? 0 : 1)
                    .animation(reduceMotion ? nil : Motion.expand, value: selectedIndex)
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
        .opacity(isEnabled ? 1 : 0.5)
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
