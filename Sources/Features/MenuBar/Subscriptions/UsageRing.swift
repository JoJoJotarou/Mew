import DesignSystem
import SwiftUI

/// 16 pt donut showing the share of a subscription's traffic used, or a dotted track when the
/// server sent no usage quota.
struct UsageRing: View {
    let fractionUsed: Double?
    var alert: SubscriptionAlert?

    static let diameter: CGFloat = Metrics.badgeSize
    static let lineWidth: CGFloat = 2.5
    private static let dotWidth: CGFloat = 1.5
    private static let dotCount: CGFloat = 14

    var body: some View {
        ZStack {
            if let fractionUsed {
                Circle()
                    .stroke(Color(nsColor: .secondarySystemFill), lineWidth: Self.lineWidth)
                Circle()
                    .trim(from: 0, to: min(max(fractionUsed, 0), 1))
                    .stroke(
                        alert?.color ?? Color.accentColor,
                        style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .butt)
                    )
                    .rotationEffect(.degrees(-90))
            } else {
                let circumference = .pi * (Self.diameter - Self.lineWidth)
                Circle()
                    .stroke(
                        Color(nsColor: .secondarySystemFill),
                        style: StrokeStyle(
                            lineWidth: Self.dotWidth,
                            lineCap: .round,
                            dash: [0, circumference / Self.dotCount]
                        )
                    )
            }
        }
        .padding(Self.lineWidth / 2)
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }
}
