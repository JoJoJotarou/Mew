import AppKitBridge
import DesignSystem
import Runtime
import SwiftUI

/// Second-level flyout listing all active `CoreIssue` items ordered by severity,
/// with distinct non-color severity glyphs, title + detail subtitle, and quick remediation actions.
struct IssuesFlyoutView: View {
    let model: MenuBarModel

    var body: some View {
        let issues = model.issues

        ScrollView {
            VStack(spacing: 0) {
                ForEach(issues) { issue in
                    let rowID = PanelRowID.issue(issue.id)
                    let isFocused =
                        model.keyboard.isFlyoutOpen && model.keyboard.flyoutFocusedRowID == rowID
                    IssueFlyoutRow(
                        issue: issue,
                        isKeyboardFocused: isFocused,
                        onActivate: {
                            if let action = issue.action {
                                model.performIssueAction(action)
                            }
                        }
                    )
                }
            }
            .padding(.top, IssuesFlyoutLayout.topPadding)
            .padding(.bottom, IssuesFlyoutLayout.bottomPadding)
            .scrollBarWithoutTrack()
        }
        .onChange(of: issues.count) { _, count in
            if count == 0 {
                model.closeFlyout()
            } else {
                model.notifyIssuesFlyoutLayoutChanged()
            }
        }
    }
}

private struct IssueFlyoutRow: View {
    let issue: CoreIssue
    let isKeyboardFocused: Bool
    let onActivate: () -> Void

    var body: some View {
        let title = issue.localizedTitle
        let detail = issue.localizedDetail
        let severityLabel = issue.severity.localizedLabel
        let accessibilityTitle = "\(severityLabel): \(title)"

        Group {
            if issue.action != nil {
                Button(action: onActivate) {
                    rowContent(title: title, detail: detail)
                }
                .buttonStyle(PanelRowButtonStyle(isFocused: isKeyboardFocused, rowHeight: Metrics.twoLineRowHeight))
            } else {
                rowContent(title: title, detail: detail)
                    .padding(.horizontal, Metrics.gutter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Metrics.twoLineRowHeight)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: accessibilityTitle))
        .accessibilityValue(Text(verbatim: detail))
        .optionalActionHint(issue.action?.flyoutButtonLabel)
        .help(Text(verbatim: "\(title)\n\(detail)"))
    }

    private func rowContent(title: String, detail: String) -> some View {
        HStack(spacing: Metrics.columnSpacing) {
            Image(systemName: issue.severity.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(issue.severity.color)
                .frame(width: Metrics.iconColumn, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Metrics.lineSpacing) {
                HStack(spacing: Metrics.columnSpacing) {
                    Text(verbatim: title)
                        .font(Typography.rowEmphasis)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if let action = issue.action {
                        Text(verbatim: action.flyoutButtonLabel)
                            .font(Typography.inlineButton)
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(height: Metrics.firstLineHeight)

                Text(verbatim: detail)
                    .font(Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: Metrics.captionHeight, alignment: .leading)
            }
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func optionalActionHint(_ hint: String?) -> some View {
        if let hint {
            accessibilityHint(Text(verbatim: hint))
        } else {
            self
        }
    }
}
