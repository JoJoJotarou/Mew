import AppKit
import RenderSupport
import SwiftUI
import Testing

@testable import AppRoot

@MainActor
struct StatusIconRenderTests {
    @Test func statesLight() throws {
        try renderStrip(appearance: .aqua)
    }

    @Test func statesDark() throws {
        try renderStrip(appearance: .darkAqua)
    }

    private func renderStrip(
        appearance: NSAppearance.Name,
        function: String = #function
    ) throws {
        let baseImage = StatusIconTests.loadMenuBarIconOrFallback()
        let presentations: [(StatusIconState, StatusIconPresentation)] = try StatusIconState.allCases.map { state in
            let presentation = try #require(StatusIcon.presentation(for: state, baseImage: baseImage))
            return (state, presentation)
        }

        let view = StatusIconStripView(presentations: presentations)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
        try render(view, appearance: appearance, function: function)
    }
}

private struct StatusIconStripView: View {
    let presentations: [(StatusIconState, StatusIconPresentation)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ForEach(presentations, id: \.0) { state, presentation in
                    VStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .quaternarySystemFill))
                                .frame(width: 30, height: 24)
                            Image(nsImage: presentation.image)
                                .renderingMode(.template)
                                .foregroundStyle(.primary)
                                .opacity(presentation.appearsDisabled ? 0.35 : 1.0)
                        }
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(nsColor: .quaternarySystemFill))
                                .frame(width: 56, height: 56)
                            Image(nsImage: presentation.image)
                                .renderingMode(.template)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 36, height: 36)
                                .foregroundStyle(.primary)
                                .opacity(presentation.appearsDisabled ? 0.35 : 1.0)
                        }
                        Text(verbatim: label(for: state))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
    }

    private func label(for state: StatusIconState) -> String {
        switch state {
        case .stopped: "stopped"
        case .running: "running"
        case .active: "active"
        case .error: "error"
        }
    }
}
