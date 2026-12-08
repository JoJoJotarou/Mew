import AppKit
import DesignSystem
import Mihomo
import Runtime
import SwiftUI

/// Top full-bleed area of the menu bar panel (`Metrics.heroHeight` = 164 pt):
/// status line with main-window button, live traffic chart behind the text band with no
/// background plates, inferred exit place + speeds + today totals, and alert states.
public struct HeroView: View {
    private let model: MenuBarModel
    @State private var measuredRects: [ObstacleSlot: CGRect] = [:]

    nonisolated fileprivate static let coordinateSpace = "hero"

    enum ObstacleSlot: Hashable {
        case statusLeading
        case statusTrailing
        case title
        case subtitle
        case trailing
    }

    public init(model: MenuBarModel) {
        self.model = model
    }

    public var body: some View {
        let headline = HeroHeadline.resolve(for: model)
        let issues = model.issues
        let routes: [HeroMapRoute] =
            if case .running(let running) = headline {
                running.mapRoutes
            } else {
                []
            }
        let legibility = HeroLegibility(textRects: currentTextRects(for: headline, issues: issues))
        let isStarting = isCoreStarting
        let isStopped = !model.isCoreRunning && !isStarting

        ZStack(alignment: .topLeading) {
            TrafficChart(
                style: model.chartStyle,
                samples: model.trafficSamples,
                currentTraffic: model.currentTraffic,
                todayTotal: model.todayTraffic,
                home: ExitPlaceInference.approximateHomeCoordinate(),
                routes: routes,
                legibility: legibility,
                isStopped: isStopped,
                isStarting: isStarting
            )

            VStack(alignment: .leading, spacing: 0) {
                statusLine(headline: headline, issues: issues)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, Self.statusTop)
                headlineRow(headline)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, Self.headlineSpacing)
            }
        }
        .frame(height: Metrics.heroHeight)
        .clipped()
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    private var isCoreStarting: Bool {
        if case .starting = model.coreState { return true }
        return false
    }

    private var isCoreStopped: Bool {
        if case .stopped = model.coreState { return true }
        return false
    }

    private var isCoreFailed: Bool {
        if case .failed = model.coreState { return true }
        return false
    }

    private var statusDotColor: Color {
        switch model.coreState {
        case .running: return Color(nsColor: Palette.good)
        case .starting: return Color(nsColor: Palette.fair)
        case .stopped, .failed: return Color(nsColor: Palette.critical)
        }
    }

    private var issuesAnchorOffset: CGFloat {
        max(model.rowAnchor(for: PanelRowID.issues), Self.statusTop)
    }

    private func statusLine(headline: HeroHeadline, issues: [CoreIssue]) -> some View {
        let isIssuesFocused =
            !model.keyboard.isFlyoutOpen && model.keyboard.mainFocusedRowID == PanelRowID.issues

        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                if isCoreStopped {
                    Circle()
                        .fill(Color(nsColor: Palette.critical))
                        .frame(width: Metrics.statusDot, height: Metrics.statusDot)
                        .accessibilityHidden(true)

                    statusLabel
                        .font(Typography.heroStatus)
                        .foregroundStyle(Color(nsColor: Palette.critical))
                        .lineLimit(1)

                    if let primary = issues.first {
                        MoreIssuesPillButton(
                            label: stoppedIssuesPillLabel(count: issues.count),
                            severity: primary.severity,
                            isOpen: model.activeFlyout?.kind == .issues,
                            isKeyboardFocused: isIssuesFocused,
                            action: { model.toggleFlyout(.issues, anchorOffset: issuesAnchorOffset) }
                        )
                        .layoutPriority(1)
                    }
                } else if isCoreFailed {
                    let severity = issues.first?.severity ?? .blocking
                    Image(systemName: severity.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(severity.color)
                        .accessibilityHidden(true)

                    statusLabel
                        .font(Typography.heroStatus)
                        .foregroundStyle(severity.color)
                        .lineLimit(1)

                    if issues.count > 1 {
                        MoreIssuesPillButton(
                            label: moreIssuesPillLabel(extraCount: issues.count - 1),
                            severity: severity,
                            isOpen: model.activeFlyout?.kind == .issues,
                            isKeyboardFocused: isIssuesFocused,
                            action: { model.toggleFlyout(.issues, anchorOffset: issuesAnchorOffset) }
                        )
                        .layoutPriority(1)
                    }
                } else if let primary = issues.first {
                    Image(systemName: primary.severity.symbolName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(primary.severity.color)
                        .accessibilityHidden(true)

                    issueStatusContent(
                        primary: primary,
                        totalCount: issues.count,
                        isKeyboardFocused: isIssuesFocused
                    )
                } else {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: Metrics.statusDot, height: Metrics.statusDot)
                        .accessibilityHidden(true)

                    statusLabel
                        .font(Typography.heroStatus)
                        .foregroundStyle(
                            (model.isCoreRunning || isCoreStarting)
                                ? Color(nsColor: Palette.heroSecondary)
                                : Color(nsColor: Palette.critical)
                        )
                        .lineLimit(1)
                }
            }
            .trackObstacle(.statusLeading, in: $measuredRects)

            Spacer(minLength: Metrics.columnSpacing)

            PanelIconButton(
                systemName: "macwindow",
                label: Text("Open Main Window", bundle: .module),
                tooltip: Text("Open the main window to manage subscriptions", bundle: .module),
                action: { model.requestOpenMainWindow() }
            )
            .layoutPriority(2)
            .trackObstacle(.statusTrailing, in: $measuredRects)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(PanelSurface.coordinateSpace)).minY
        } action: { minY in
            model.setRowAnchor(PanelRowID.issues, topOffset: minY)
        }
    }

    @ViewBuilder
    private func issueStatusContent(
        primary: CoreIssue,
        totalCount: Int,
        isKeyboardFocused: Bool
    ) -> some View {
        let title = primary.localizedTitle
        let detail = primary.localizedDetail
        let accessibilityTitle = "\(primary.severity.localizedLabel): \(title)"

        if totalCount > 1 {
            let isOpen = model.activeFlyout?.kind == .issues
            Button {
                model.toggleFlyout(.issues, anchorOffset: issuesAnchorOffset)
            } label: {
                Text(verbatim: title)
                    .font(Typography.heroStatus)
                    .foregroundStyle(primary.severity.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .layoutPriority(0)
            .accessibilityLabel(Text(verbatim: accessibilityTitle))
            .accessibilityAddTraits(isOpen ? .isSelected : [])
            .accessibilityValue(isOpen ? Text("Expanded", bundle: .module) : Text(verbatim: ""))
            .accessibilityHint(Text("Show all issues", bundle: .module))
            .help(Text(verbatim: detail))

            MoreIssuesPillButton(
                label: moreIssuesPillLabel(extraCount: totalCount - 1),
                severity: primary.severity,
                isOpen: isOpen,
                isKeyboardFocused: isKeyboardFocused,
                action: { model.toggleFlyout(.issues, anchorOffset: issuesAnchorOffset) }
            )
            .layoutPriority(1)
        } else if let action = primary.action {
            Text(verbatim: title)
                .font(Typography.heroStatus)
                .foregroundStyle(primary.severity.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
                .accessibilityLabel(Text(verbatim: accessibilityTitle))
                .help(Text(verbatim: detail))

            InlineIssueActionButton(
                label: action.inlineLabel,
                tooltip: detail,
                isKeyboardFocused: isKeyboardFocused,
                action: { model.performIssueAction(action) }
            )
            .layoutPriority(1)
        } else {
            Text(verbatim: title)
                .font(Typography.heroStatus)
                .foregroundStyle(primary.severity.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
                .accessibilityLabel(Text(verbatim: accessibilityTitle))
                .help(Text(verbatim: detail))
        }
    }

    private func moreIssuesPillLabel(extraCount: Int) -> String {
        String(localized: "+\(extraCount) more", bundle: .module)
    }

    private func stoppedIssuesPillLabel(count: Int) -> String {
        if count == 1 {
            return String(localized: "1 issue", bundle: .module)
        }
        return String(localized: "\(count) issues", bundle: .module)
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch model.coreState {
        case .running:
            Text("Running", bundle: .module)
        case .starting:
            Text("Starting…", bundle: .module)
        case .stopped:
            Text("Stopped", bundle: .module)
        case .failed:
            Text("Error", bundle: .module)
        }
    }

    @ViewBuilder
    private func headlineRow(_ headline: HeroHeadline) -> some View {
        HStack(alignment: .top, spacing: 12) {
            switch headline {
            case .alert(let title, let detail):
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(Typography.heroAlertTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .trackObstacle(.title, in: $measuredRects)
                    Text(verbatim: detail)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.heroSecondary))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .trackObstacle(.subtitle, in: $measuredRects)
                }
                .layoutPriority(1)

                Spacer(minLength: 0)

                let alertAction = alertPrimaryAction
                let isAlertButtonFocused =
                    !model.keyboard.isFlyoutOpen
                    && model.keyboard.mainFocusedRowID == PanelRowID.issues
                    && !model.opensIssuesFlyout
                Button {
                    model.performIssueAction(alertAction)
                } label: {
                    Text(verbatim: alertAction.flyoutButtonLabel)
                }
                .buttonStyle(CriticalInlineButtonStyle(isKeyboardFocused: isAlertButtonFocused))
                .padding(.top, 8)
                .trackObstacle(.trailing, in: $measuredRects)

            case .starting(let title, let subtitle):
                VStack(alignment: .leading, spacing: 2) {
                    HeroTitle(title: title)
                        .trackObstacle(.title, in: $measuredRects)
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(Typography.detail)
                            .foregroundStyle(Color(nsColor: Palette.heroSecondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .trackObstacle(.subtitle, in: $measuredRects)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 0)

                speedsOnly(TrafficSample.zero)
                    .padding(.top, 4)
                    .opacity(0.6)
                    .trackObstacle(.trailing, in: $measuredRects)

            case .running(let running):
                runningHeadlineContent(running)
            }
        }
    }

    @ViewBuilder
    private func runningHeadlineContent(_ running: HeroHeadline.Running) -> some View {
        #if DEBUG
            switch model.heroLayout {
            case .sideBySide:
                sideBySideContent(running)
            case .todayPrimary:
                todayPrimaryContent(running, showsBar: false)
            case .todayWithBar:
                todayPrimaryContent(running, showsBar: running.showsSegmentedBar)
            }
        #else
            sideBySideContent(running)
        #endif
    }

    @ViewBuilder
    private func sideBySideContent(_ running: HeroHeadline.Running) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HeroTitle(title: running.title)
                .trackObstacle(.title, in: $measuredRects)
            if !running.subtitle.isEmpty {
                Text(verbatim: running.subtitle)
                    .font(Typography.detail)
                    .foregroundStyle(Color(nsColor: Palette.heroSecondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .trackObstacle(.subtitle, in: $measuredRects)
            }
        }
        .optionalHelp(running.tooltip)
        .layoutPriority(1)

        Spacer(minLength: 0)

        speedsWithToday(model.currentTraffic, todayUpload: running.todayUpload, todayDownload: running.todayDownload)
            .padding(.top, 2)
            .trackObstacle(.trailing, in: $measuredRects)
    }

    #if DEBUG
        @ViewBuilder
        private func todayPrimaryContent(_ running: HeroHeadline.Running, showsBar: Bool) -> some View {
            let todayTip = "↑ \(running.todayUpload) · ↓ \(running.todayDownload)"
            let fullTooltip =
                if let extra = running.tooltip, !extra.isEmpty {
                    "\(todayTip)\n\(extra)"
                } else {
                    todayTip
                }

            VStack(alignment: .leading, spacing: 3) {
                HeroTitle(title: running.todayTotal)
                    .trackObstacle(.title, in: $measuredRects)
                if showsBar {
                    HStack(spacing: 6) {
                        Text("Today", bundle: .module)
                            .font(Typography.detail)
                            .foregroundStyle(Color(nsColor: Palette.heroSecondary))
                            .fixedSize()
                        ExitSegmentedBar(segments: running.barSegments)
                    }
                    .help(Text(verbatim: running.barTooltip ?? fullTooltip))
                    .trackObstacle(.subtitle, in: $measuredRects)
                } else {
                    Text(verbatim: running.todayPlacesLine)
                        .font(Typography.detail)
                        .foregroundStyle(Color(nsColor: Palette.heroSecondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .trackObstacle(.subtitle, in: $measuredRects)
                }
            }
            .help(Text(verbatim: fullTooltip))
            .layoutPriority(1)

            Spacer(minLength: 0)

            speedsOnly(model.currentTraffic)
                .padding(.top, 4)
                .trackObstacle(.trailing, in: $measuredRects)
        }
    #endif

    private func speedsOnly(_ sample: TrafficSample) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            speedRow(
                sample.up,
                systemImage: "arrow.up",
                color: Color(nsColor: Palette.upload),
                directionLabel: Text("Upload", bundle: .module)
            )
            speedRow(
                sample.down,
                systemImage: "arrow.down",
                color: Color(nsColor: Palette.download),
                directionLabel: Text("Download", bundle: .module)
            )
        }
        .fixedSize()
    }

    private func speedsWithToday(
        _ sample: TrafficSample,
        todayUpload: String,
        todayDownload: String
    ) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            VStack(alignment: .trailing, spacing: 1) {
                speedRow(
                    sample.up,
                    systemImage: "arrow.up",
                    color: Color(nsColor: Palette.upload),
                    directionLabel: Text("Upload", bundle: .module)
                )
                todayCaption(todayUpload)
            }
            VStack(alignment: .trailing, spacing: 1) {
                speedRow(
                    sample.down,
                    systemImage: "arrow.down",
                    color: Color(nsColor: Palette.download),
                    directionLabel: Text("Download", bundle: .module)
                )
                todayCaption(todayDownload)
            }
        }
        .fixedSize()
    }

    private func todayCaption(_ formattedBytes: String) -> some View {
        Text("Today \(formattedBytes)", bundle: .module)
            .font(Typography.caption.monospacedDigit())
            .foregroundStyle(Color(nsColor: Palette.heroSecondary))
            .lineLimit(1)
    }

    private func speedRow(
        _ bytesPerSecond: Int,
        systemImage: String,
        color: Color,
        directionLabel: Text
    ) -> some View {
        let style = ByteCountStyle(locale: ExitPlaceInference.defaultLocale)
        let parts = style.speedParts(bytesPerSecond)
        let formatted = style.formatSpeed(bytesPerSecond)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: systemImage)
                .font(Typography.heroSpeedArrow)
                .foregroundStyle(color)
                .padding(.trailing, Self.arrowSpacing)
                .accessibilityHidden(true)
            ZStack(alignment: .trailing) {
                Text(verbatim: Self.widestSpeedNumber).fixedSize().hidden()
                Text(verbatim: parts.number).fixedSize()
            }
            .font(Typography.heroSpeed)
            .foregroundStyle(.primary)
            .padding(.trailing, Self.unitSpacing)
            ZStack(alignment: .leading) {
                ForEach(ByteCountStyle.speedUnits, id: \.self) { unit in
                    Text(verbatim: unit).fixedSize().hidden()
                }
                Text(verbatim: parts.unit).fixedSize()
            }
            .font(Typography.heroSpeedUnit)
            .foregroundStyle(Color(nsColor: Palette.heroSecondary))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(directionLabel)
        .accessibilityValue(Text(verbatim: formatted))
    }

    private static let arrowSpacing: CGFloat = 4
    private static let unitSpacing: CGFloat = 3
    private static let statusTop: CGFloat = 9
    private var alertPrimaryAction: CoreIssue.Action {
        CoreIssue.from(coreState: model.coreState).first?.action ?? .openSettings
    }

    private static let headlineSpacing: CGFloat = 4
    private static let widestSpeedNumber = "000"

    private func currentTextRects(for headline: HeroHeadline, issues: [CoreIssue]) -> [CGRect] {
        let estimated = Self.estimatedRects(for: headline, model: model, issues: issues)
        var slots: [ObstacleSlot] = [.statusLeading, .statusTrailing, .trailing, .title]
        if headline.hasSubtitle { slots.append(.subtitle) }
        return slots.compactMap { slot in
            if let live = measuredRects[slot], live.width > 0, live.height > 0 { return live }
            return estimated[slot]
        }
    }

    private static func estimatedRects(
        for headline: HeroHeadline,
        model: MenuBarModel,
        issues: [CoreIssue]
    ) -> [ObstacleSlot: CGRect] {
        let width = Metrics.panelWidth
        let gutter = Metrics.gutter
        let buttonSize = Metrics.iconButton
        let headlineTop = statusTop + buttonSize + headlineSpacing
        var rects: [ObstacleSlot: CGRect] = [:]

        let statusText: String
        let extraStatusWidth: CGFloat
        switch model.coreState {
        case .stopped:
            statusText = String(localized: "Stopped", bundle: .module)
            if !issues.isEmpty {
                let pill =
                    issues.count == 1
                    ? String(localized: "1 issue", bundle: .module)
                    : String(localized: "\(issues.count) issues", bundle: .module)
                extraStatusWidth = 6 + textWidth(pill, size: 10, weight: .semibold) + 14
            } else {
                extraStatusWidth = 0
            }
        case .failed:
            statusText = String(localized: "Error", bundle: .module)
            if issues.count > 1 {
                let pill = String(localized: "+\(issues.count - 1) more", bundle: .module)
                extraStatusWidth = 6 + textWidth(pill, size: 10, weight: .semibold) + 14
            } else {
                extraStatusWidth = 0
            }
        case .running, .starting:
            if let primary = issues.first {
                statusText = primary.localizedTitle
                if issues.count > 1 {
                    let pill = String(localized: "+\(issues.count - 1) more", bundle: .module)
                    extraStatusWidth = 6 + textWidth(pill, size: 10, weight: .semibold) + 14
                } else if let action = primary.action {
                    extraStatusWidth = 6 + textWidth(action.inlineLabel, size: 12, weight: .medium) + 20
                } else {
                    extraStatusWidth = 0
                }
            } else {
                extraStatusWidth = 0
                statusText =
                    switch model.coreState {
                    case .running: String(localized: "Running", bundle: .module)
                    case .starting: String(localized: "Starting…", bundle: .module)
                    case .stopped: String(localized: "Stopped", bundle: .module)
                    case .failed: String(localized: "Error", bundle: .module)
                    }
            }
        }
        let maxStatusLeadingW = max(width - 2 * gutter - buttonSize - Metrics.columnSpacing, 40)
        let statusLeftW = min(
            18 + textWidth(statusText, size: 12, weight: .medium) + extraStatusWidth, maxStatusLeadingW)
        let statusTextHeight: CGFloat = 15
        rects[.statusLeading] = CGRect(
            x: gutter,
            y: statusTop + (buttonSize - statusTextHeight) / 2,
            width: statusLeftW,
            height: statusTextHeight
        )
        rects[.statusTrailing] = CGRect(
            x: width - gutter - buttonSize,
            y: statusTop,
            width: buttonSize,
            height: buttonSize
        )

        let trailingRect: CGRect
        if headline.isAlert {
            let alertAction = CoreIssue.from(coreState: model.coreState).first?.action ?? .openSettings
            let btnText = alertAction.flyoutButtonLabel
            let btnW = textWidth(btnText, size: 12, weight: .medium) + 20
            trailingRect = CGRect(x: width - gutter - btnW, y: headlineTop + 8, width: btnW, height: 24)
        } else {
            let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            let unitW = ByteCountStyle.speedUnits.map { textWidth($0, size: 11, weight: .regular) }.max() ?? 0
            let speedW = 10 + arrowSpacing + textWidth(widestSpeedNumber, font: numberFont) + unitSpacing + unitW
            #if DEBUG
                let trailingHeight: CGFloat =
                    (headline.isStoppedOrStarting || model.heroLayout != .sideBySide) ? 35 : 58
            #else
                let trailingHeight: CGFloat = headline.isStoppedOrStarting ? 35 : 58
            #endif
            trailingRect = CGRect(
                x: width - gutter - speedW,
                y: headlineTop + 2,
                width: speedW,
                height: trailingHeight
            )
        }
        rects[.trailing] = trailingRect

        let maxLeftW = max(trailingRect.minX - 12 - gutter, 40)
        switch headline {
        case .alert(let title, let detail):
            rects[.title] = CGRect(
                x: gutter,
                y: headlineTop,
                width: min(textWidth(title, size: 19, weight: .semibold), maxLeftW),
                height: 23
            )
            rects[.subtitle] = CGRect(
                x: gutter,
                y: headlineTop + 26,
                width: min(textWidth(detail, size: 12, weight: .regular), maxLeftW),
                height: 15
            )
        case .starting(let title, let subtitle):
            rects[.title] = CGRect(
                x: gutter,
                y: headlineTop,
                width: min(textWidth(title, size: 22, weight: .semibold), maxLeftW),
                height: 26
            )
            if let subtitle, !subtitle.isEmpty {
                rects[.subtitle] = CGRect(
                    x: gutter,
                    y: headlineTop + 28,
                    width: min(textWidth(subtitle, size: 12, weight: .regular), maxLeftW),
                    height: 15
                )
            }
        case .running(let running):
            rects[.title] = CGRect(
                x: gutter,
                y: headlineTop,
                width: min(textWidth(running.title, size: 22, weight: .semibold), maxLeftW),
                height: 26
            )
            if !running.subtitle.isEmpty {
                rects[.subtitle] = CGRect(
                    x: gutter,
                    y: headlineTop + 28,
                    width: min(textWidth(running.subtitle, size: 12, weight: .regular), maxLeftW),
                    height: 15
                )
            }
        }
        return rects
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        textWidth(text, font: NSFont.systemFont(ofSize: size, weight: weight))
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

extension View {
    fileprivate func trackObstacle(
        _ slot: HeroView.ObstacleSlot,
        in rects: Binding<[HeroView.ObstacleSlot: CGRect]>
    ) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(HeroView.coordinateSpace))
        } action: { frame in
            rects.wrappedValue[slot] = frame
        }
        .onDisappear {
            rects.wrappedValue.removeValue(forKey: slot)
        }
    }
}

private struct HeroTitle: View {
    let title: String

    var body: some View {
        ZStack(alignment: Alignment(horizontal: .leading, vertical: .lastTextBaseline)) {
            Text(verbatim: " ").font(Typography.heroTitle).hidden()
            ViewThatFits(in: .horizontal) {
                line(scale: 1, truncates: false)
                line(scale: 0.84, truncates: false)
                line(scale: 0.68, truncates: true)
            }
        }
    }

    private func line(scale: CGFloat, truncates: Bool) -> some View {
        Text(verbatim: title)
            .lineLimit(1)
            .truncationMode(.tail)
            .fixedSize(horizontal: !truncates, vertical: false)
            .font(.system(size: 22 * scale, weight: .semibold).monospacedDigit())
    }
}

private struct CriticalInlineButtonStyle: ButtonStyle {
    var isKeyboardFocused: Bool = false
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        configuration.label
            .font(Typography.inlineButton)
            .foregroundStyle(Color(nsColor: Palette.onCritical))
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background {
                shape.fill(Color(nsColor: Palette.critical))
            }
            .overlay {
                if configuration.isPressed {
                    shape.fill(Color(nsColor: .labelColor).opacity(0.16))
                } else if isHovered {
                    shape.fill(Color(nsColor: .labelColor).opacity(0.08))
                }
            }
            .overlay {
                FocusRingOverlay(shape: shape, isFocused: isKeyboardFocused)
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .focusable(false)
    }
}

private struct MoreIssuesPillButton: View {
    let label: String
    let severity: CoreIssue.Severity
    let isOpen: Bool
    let isKeyboardFocused: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(Typography.badge)
                .foregroundStyle(severity.onColor)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .frame(height: 18)
                .background(severity.color, in: .capsule)
                .overlay {
                    if isOpen {
                        Capsule().fill(Color(nsColor: .labelColor).opacity(0.16))
                    } else if isHovered {
                        Capsule().fill(Color(nsColor: .labelColor).opacity(0.08))
                    }
                }
                .overlay {
                    FocusRingOverlay(shape: Capsule(), isFocused: isKeyboardFocused)
                }
                .fixedSize()
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityValue(isOpen ? Text("Expanded", bundle: .module) : Text(verbatim: ""))
        .accessibilityHint(Text("Show all issues", bundle: .module))
        .help(Text("Show all issues", bundle: .module))
    }
}

private struct InlineIssueActionButton: View {
    let label: String
    let tooltip: String
    let isKeyboardFocused: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.iconButtonWash, style: .continuous)
        Button(action: action) {
            HStack(spacing: 2) {
                Text(verbatim: label)
                Image(systemName: "chevron.right")
                    .font(Typography.smallMark)
                    .accessibilityHidden(true)
            }
            .font(Typography.inlineButton)
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background {
                if isHovered || isKeyboardFocused {
                    shape.fill(Color(nsColor: .secondarySystemFill))
                }
            }
            .overlay {
                FocusRingOverlay(shape: shape, isFocused: isKeyboardFocused)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .help(Text(verbatim: tooltip))
    }
}

#if DEBUG
    private struct ExitSegmentedBar: View {
        let segments: [HeroPlaceSegment]

        var body: some View {
            let total = max(segments.reduce(0) { $0 + max($1.share, 0) }, 0.001)
            let shades: [Double] = [0.72, 0.42, 0.22]
            let accessibilitySummary =
                segments
                .map { "\($0.place.displayName) \(Int(($0.share * 100).rounded()))%" }
                .joined(separator: ", ")

            GeometryReader { proxy in
                let gap: CGFloat = 1.5
                let totalGap = CGFloat(max(segments.count - 1, 0)) * gap
                let usableWidth = max(proxy.size.width - totalGap, 0)
                HStack(spacing: gap) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                        let fraction = max(segment.share, 0) / total
                        Rectangle()
                            .fill(Color.primary.opacity(shades[min(index, shades.count - 1)]))
                            .frame(width: max(usableWidth * fraction, 2))
                    }
                }
                .clipShape(Capsule(style: .continuous))
            }
            .frame(width: 112, height: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Exit distribution", bundle: .module))
            .accessibilityValue(Text(verbatim: accessibilitySummary))
        }
    }
#endif

extension View {
    @ViewBuilder
    fileprivate func optionalHelp(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            help(Text(verbatim: text))
        } else {
            self
        }
    }
}
