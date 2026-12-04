#if DEBUG
    import AppKit
    import Foundation
    import MenuBarFeature
    import OSLog
    import Platform
    import QuartzCore

    /// Times the panel's flyout lists on the real windows (`MenuBarController`'s `NSPanel`s
    /// and `NSHostingView`s) with the stress scenario, for `scripts/dev/bench-panel.sh`.
    ///
    /// It never touches the person's mouse or keyboard: the windows ignore real mouse
    /// events and never become key, scrolling moves the scroll view's clip view, and hover
    /// goes through the rows' hover override. Each timed step
    /// makes one change, then runs one zero-timeout pass of the main run loop (where
    /// SwiftUI picks up model changes), lays out and displays every window, and flushes
    /// Core Animation: SwiftUI's update and AppKit's draw, not the render server's
    /// compositing or the display's frame pacing.
    @MainActor
    public final class PanelBenchmark {
        /// Set to `1` to run the benchmark instead of installing the status item.
        public static let environmentKey = "MEW_BENCH"
        /// Starts the stdout line that carries the JSON result; the script picks it out.
        static let jsonMarker = "MEW_BENCH_JSON "

        private struct Metric: Encodable {
            let name: String
            let includes: String
            var milliseconds: [Double] = []
            /// Node row bodies evaluated during each step (`MenuBarModel.benchmarkRowBodyCount`).
            var rowBodies: [Int] = []

            var summary: Summary { Summary(milliseconds: milliseconds, rowBodies: rowBodies) }
        }

        private struct Summary: Encodable {
            let steps: Int
            let meanMs: Double
            let p95Ms: Double
            let maxMs: Double
            let meanRowBodies: Double
            let maxRowBodies: Int

            init(milliseconds: [Double], rowBodies: [Int]) {
                let sorted = milliseconds.sorted()
                steps = sorted.count
                meanMs = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
                // Nearest rank.
                p95Ms = sorted.isEmpty ? 0 : sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
                maxMs = sorted.last ?? 0
                meanRowBodies = rowBodies.isEmpty ? 0 : Double(rowBodies.reduce(0, +)) / Double(rowBodies.count)
                maxRowBodies = rowBodies.max() ?? 0
            }
        }

        private struct Report: Encodable {
            let step: String
            let screen: String
            let maximumFramesPerSecond: Int
            let backingScaleFactor: Double
            let os: String
            let metrics: [Entry]

            struct Entry: Encodable {
                let name: String
                let includes: String
                let summary: Summary
                let milliseconds: [Double]
                let rowBodies: [Int]
            }
        }

        enum Failure: Error, CustomStringConvertible {
            case noScreen
            case noFlyout(MenuBarModel.Detail)
            case noScrollView(MenuBarModel.Detail)
            case hoverDidNotReachRows
            case testsDidNotFinish(Int)
            case swapMissed(MenuBarModel.Detail)

            var description: String {
                switch self {
                case .noScreen: "no screen to place the panel on"
                case .noFlyout(let detail): "\(detail) opened no flyout window"
                case .noScrollView(let detail): "\(detail)'s flyout has no scroll view"
                case .hoverDidNotReachRows: "moving the hovered row re-evaluated no row"
                case .testsDidNotFinish(let left): "\(left) delay tests never finished"
                case .swapMissed(let detail): "a click on \(detail)'s row did not open it"
                }
            }
        }

        private let model: MenuBarModel
        private let controller: MenuBarController
        /// The model's clock: delay results land when the benchmark moves it.
        private let clock: MockClock
        /// Wall-clock time for the measurements and the pauses between them.
        private let stopwatch: any Clock<Duration>
        /// Time on `stopwatch` since the benchmark was made.
        private let elapsed: () -> Duration
        private var metrics: [Metric] = []

        /// What a step includes, in the output.
        static let stepDescription =
            "change, one zero-timeout main run-loop pass, layoutSubtreeIfNeeded + displayIfNeeded on the panel "
            + "and flyout windows, CATransaction.flush()"

        public init(model: MenuBarModel, clock: MockClock, stopwatch: any Clock<Duration>) {
            self.model = model
            self.clock = clock
            self.stopwatch = stopwatch
            elapsed = Self.elapsedTime(on: stopwatch)
            controller = MenuBarController(model: model)
            controller.showsWindows = false
        }

        /// Runs every measurement, writes the table and the JSON to stdout, then quits.
        public func run() async {
            do {
                try await measureAll()
                writeReport()
                NSApp.terminate(nil)
            } catch {
                Log.menuBar.fault("benchmark failed: \(String(describing: error), privacy: .public)")
                writeLine("benchmark failed: \(error)")
                exit(1)
            }
        }

        // MARK: Measurements

        private func measureAll() async throws {
            guard let screen = NSScreen.screens.first else { throw Failure.noScreen }
            model.scenario = .stress
            let visible = screen.visibleFrame
            controller.open(
                at: PanelPlacement(
                    statusItemFrame: NSRect(x: visible.maxX - 320, y: visible.maxY, width: 24, height: 24),
                    visibleFrame: visible,
                    panelWidth: PanelMetrics.width,
                    shadowInsets: PanelMetrics.shadowInsets
                ))
            show(controller.window)
            await pause()

            let group = MenuBarModel.Detail.group(MenuBarModel.benchmarkGroupName)
            try await measureOpen(group, name: "group(1000) open")
            try await measureHover(group, name: "group(1000) hover")
            try await measureScroll(group, name: "group(1000) scroll")
            try await measureTestAll(group, name: "group(1000) test all")
            let short = MenuBarModel.Detail.group(MenuBarModel.benchmarkShortGroupName)
            try await measureSwap(group, short, name: "swap 1000↔\(model.benchmarkRowCount(of: short))")
            model.benchmarkClose()
            await pause()

            try await measureOpen(.global, name: "global(\(model.benchmarkRowCount(of: .global))) open")
            try await measureScroll(.global, name: "global(\(model.benchmarkRowCount(of: .global))) scroll")
            model.benchmarkClose()
            await pause()

            let subscriptions = model.benchmarkRowCount(of: .subscriptions)
            try await measureOpen(.subscriptions, name: "subscriptions(\(subscriptions)) open")
            try await measureScroll(.subscriptions, name: "subscriptions(\(subscriptions)) scroll")
            model.benchmarkClose()
            await pause()
        }

        /// Opens the list `repeats` times, closing it in between; it stays open after the last.
        private func measureOpen(_ detail: MenuBarModel.Detail, name: String, repeats: Int = 10) async throws {
            var metric = Metric(
                name: name,
                includes: "the row's request until the new flyout window's first frame, its list built and laid out "
                    + "in the still hidden card, is displayed (the card's fade-in starts on the next turn, untimed)")
            for index in 0..<repeats {
                let bodies = model.benchmarkRowBodyCount
                let elapsed = try time {
                    model.benchmarkOpen(detail, anchor: 120)
                    guard let flyout = controller.flyoutWindow else { throw Failure.noFlyout(detail) }
                    show(flyout)
                    flush()
                }
                metric.milliseconds.append(elapsed)
                metric.rowBodies.append(model.benchmarkRowBodyCount - bodies)
                await pause()
                if index < repeats - 1 {
                    model.benchmarkClose()
                    await pause()
                }
            }
            record(metric)
        }

        /// With `open` open, clicks `other`'s row, then `open`'s, and so on, `repeats` times:
        /// each click swaps the card's list.
        private func measureSwap(
            _ open: MenuBarModel.Detail, _ other: MenuBarModel.Detail, name: String, repeats: Int = 10
        ) async throws {
            var metric = Metric(
                name: name,
                includes: "a click on another list's row while one is open, until the frame that builds and lays out "
                    + "the new list, hidden in the card, is displayed (the glide and the lists' fades start on the "
                    + "next turn, untimed); both ways in turn")
            for index in 0..<repeats {
                let target = index.isMultiple(of: 2) ? other : open
                let bodies = model.benchmarkRowBodyCount
                let elapsed = time {
                    model.benchmarkClick(target, anchor: index.isMultiple(of: 2) ? 240 : 120)
                    flush()
                }
                guard model.detail == target else { throw Failure.swapMissed(target) }
                metric.milliseconds.append(elapsed)
                metric.rowBodies.append(model.benchmarkRowBodyCount - bodies)
                await pause()
            }
            record(metric)
        }

        /// Scrolls the open list from its top to its end, `distance` points a step.
        private func measureScroll(_ detail: MenuBarModel.Detail, name: String, distance: CGFloat = 120)
            async throws
        {
            let scrollView = try scrollView(of: detail)
            scroll(scrollView, to: 0)
            flush()
            await pause()
            var metric = Metric(
                name: name,
                includes: "moving the clip view \(Int(distance))pt (as a scroll wheel does), top to end, "
                    + "then laying out and displaying")
            let end = maxOffset(of: scrollView)
            var offset: CGFloat = 0
            while offset < end {
                offset = min(offset + distance, end)
                let bodies = model.benchmarkRowBodyCount
                metric.milliseconds.append(
                    time {
                        scroll(scrollView, to: offset)
                        flush()
                    })
                metric.rowBodies.append(model.benchmarkRowBodyCount - bodies)
            }
            record(metric)
            await pause()
        }

        /// Tests every node of the open group from the top of the list; each step moves the
        /// model's clock a millisecond, and the steps that land results are timed until
        /// `maxSteps` of them or `budget` of measured time. The rest land at once, untimed, so
        /// a slow list cannot stretch the run.
        private func measureTestAll(
            _ detail: MenuBarModel.Detail, name: String, maxSteps: Int = 200, budget: Double = 30_000
        ) async throws {
            let scrollView = try scrollView(of: detail)
            scroll(scrollView, to: 0)
            flush()
            await pause()
            var start = Metric(
                name: "\(name) (start)", includes: "the test button's action: every row turns to a spinner")
            let sleepers = clock.sleeperCount
            let bodiesBeforeStart = model.benchmarkRowBodyCount
            start.milliseconds.append(
                time {
                    model.benchmarkTestAll(in: detail)
                    flush()
                })
            start.rowBodies.append(model.benchmarkRowBodyCount - bodiesBeforeStart)
            record(start)
            let tests = model.benchmarkTestsRunning
            // The run sleeps as one task until each next result is due.
            await clock.waitForSleepers(sleepers + 1)
            await pause()

            var results = Metric(
                name: name,
                includes: "results landing: the model's clock moves 1ms and the tests due by then finish "
                    + "(the first steps that land any of the \(tests) results, up to \(maxSteps) steps or "
                    + "\(Int(budget / 1000))s; equal delays land together)")
            var ticks = 0
            while model.benchmarkTestsRunning > 0, results.milliseconds.count < maxSteps,
                results.milliseconds.reduce(0, +) < budget
            {
                ticks += 1
                guard ticks <= 3000 else { throw Failure.testsDidNotFinish(model.benchmarkTestsRunning) }
                let running = model.benchmarkTestsRunning
                let bodies = model.benchmarkRowBodyCount
                let began = elapsed()
                clock.advance(by: .milliseconds(1))
                // The finished tests resume on the main actor, ahead of this task.
                await Task.yield()
                guard model.benchmarkTestsRunning < running else { continue }
                flush()
                results.milliseconds.append(milliseconds(since: began))
                results.rowBodies.append(model.benchmarkRowBodyCount - bodies)
            }
            record(results)
            // Past every delay and the 2s timeout.
            clock.advance(by: .seconds(3))
            // The finished tests resume on the main actor; let them all run.
            for _ in 0..<100 where model.benchmarkTestsRunning > 0 {
                await Task.yield()
            }
            if model.benchmarkTestsRunning > 0 { await pause() }
            flush()
            guard model.benchmarkTestsRunning == 0 else {
                throw Failure.testsDidNotFinish(model.benchmarkTestsRunning)
            }
            await pause()
        }

        /// Hovers down the visible rows and back, one row a step, through the hover state the
        /// rows already take from their list (`FlyoutPresentation.benchmarkHoveredEntryID`).
        /// Synthesized mouse-moved events never reach SwiftUI's `onHover`, which follows the
        /// real pointer, and moving that pointer is off limits. The override costs a little
        /// more than the pointer: the flyout and list bodies re-run to hand it down, and the
        /// rows compare equal except the two whose hover changed; a real pointer changes
        /// only those two rows' own state.
        private func measureHover(_ detail: MenuBarModel.Detail, name: String, steps: Int = 200) async throws {
            let scrollView = try scrollView(of: detail)
            guard let presentation = controller.flyoutPresentation, let document = scrollView.documentView else {
                throw Failure.noScrollView(detail)
            }
            scroll(scrollView, to: 0)
            flush()
            await pause()
            let ids = model.benchmarkRowIDs(of: detail)
            let rowHeight = document.frame.height / CGFloat(ids.count)
            let visibleRows = min(max(Int(scrollView.contentView.bounds.height / rowHeight) - 1, 2), ids.count)
            var metric = Metric(
                name: name,
                includes: "the hovered row moves one row (down \(visibleRows) visible rows and back) through the "
                    + "list's hover override, not a mouse event: the list's body re-runs and redraws the two rows "
                    + "whose hover changed, where a real pointer changes only those two rows' own hover state; then "
                    + "laying out and displaying")
            for step in 0..<steps {
                let cycle = step % (2 * visibleRows)
                let row = cycle < visibleRows ? cycle : 2 * visibleRows - cycle
                let bodies = model.benchmarkRowBodyCount
                metric.milliseconds.append(
                    time {
                        presentation.benchmarkHoveredEntryID = ids[row]
                        flush()
                    })
                metric.rowBodies.append(model.benchmarkRowBodyCount - bodies)
            }
            presentation.benchmarkHoveredEntryID = nil
            guard metric.rowBodies.contains(where: { $0 > 0 }) else { throw Failure.hoverDidNotReachRows }
            record(metric)
            await pause()
        }

        // MARK: Windows and events

        /// On screen without becoming key or activating the app; real clicks pass through.
        private func show(_ window: NSWindow) {
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
        }

        private func flush() {
            _ = CFRunLoopRunInMode(.defaultMode, 0, true)
            for window in [controller.window, controller.flyoutWindow].compactMap({ $0 }) {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            CATransaction.flush()
        }

        /// Lets animations and deferred work finish between measurements.
        private func pause() async {
            do {
                try await stopwatch.sleep(for: .milliseconds(400))
            } catch {
                Log.menuBar.error("benchmark pause cancelled")
            }
        }

        private func scrollView(of detail: MenuBarModel.Detail) throws -> NSScrollView {
            guard let content = controller.flyoutWindow?.contentView,
                let scrollView = Self.largestScrollView(in: content)
            else { throw Failure.noScrollView(detail) }
            return scrollView
        }

        private static func largestScrollView(in view: NSView) -> NSScrollView? {
            var found: [NSScrollView] = []
            func visit(_ view: NSView) {
                if let scrollView = view as? NSScrollView { found.append(scrollView) }
                view.subviews.forEach(visit)
            }
            visit(view)
            return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        }

        private func maxOffset(of scrollView: NSScrollView) -> CGFloat {
            max((scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height, 0)
        }

        /// `offset` points down from the list's top.
        private func scroll(_ scrollView: NSScrollView, to offset: CGFloat) {
            let clip = scrollView.contentView
            let isFlipped = scrollView.documentView?.isFlipped ?? true
            let y = isFlipped ? offset : maxOffset(of: scrollView) - offset
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scrollView.reflectScrolledClipView(clip)
        }

        // MARK: Timing and output

        private static func elapsedTime(on clock: some Clock<Duration>) -> () -> Duration {
            let start = clock.now
            return { start.duration(to: clock.now) }
        }

        private func time(_ body: () throws -> Void) rethrows -> Double {
            let began = elapsed()
            try body()
            return milliseconds(since: began)
        }

        private func milliseconds(since began: Duration) -> Double {
            Self.milliseconds(elapsed() - began)
        }

        private static func milliseconds(_ duration: Duration) -> Double {
            let (seconds, attoseconds) = duration.components
            return Double(seconds) * 1000 + Double(attoseconds) / 1e15
        }

        private func writeReport() {
            let screen = controller.window.screen ?? NSScreen.screens.first
            let report = Report(
                step: Self.stepDescription,
                screen: screen?.localizedName ?? "unknown",
                maximumFramesPerSecond: screen?.maximumFramesPerSecond ?? 0,
                backingScaleFactor: Double(screen?.backingScaleFactor ?? 0),
                os: ProcessInfo.processInfo.operatingSystemVersionString,
                metrics: metrics.map {
                    .init(
                        name: $0.name, includes: $0.includes, summary: $0.summary, milliseconds: $0.milliseconds,
                        rowBodies: $0.rowBodies)
                }
            )
            writeLine(
                "screen: \(report.screen), \(report.maximumFramesPerSecond) Hz, @\(report.backingScaleFactor)x; "
                    + report.os)
            writeLine("step: \(report.step)")
            let header = ["metric", "steps", "mean ms", "p95 ms", "max ms", "rows/step", "max rows"]
            writeLine(Self.row(header))
            for metric in metrics {
                let summary = metric.summary
                writeLine(
                    Self.row([
                        metric.name, String(summary.steps), Self.format(summary.meanMs), Self.format(summary.p95Ms),
                        Self.format(summary.maxMs), Self.format(summary.meanRowBodies), String(summary.maxRowBodies),
                    ]))
            }
            for metric in metrics {
                writeLine("  \(metric.name): \(metric.includes)")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let json = try encoder.encode(report)
                writeLine(Self.jsonMarker + String(decoding: json, as: UTF8.self))
            } catch {
                Log.menuBar.error("cannot encode the benchmark report: \(error.localizedDescription, privacy: .public)")
            }
        }

        private static func row(_ cells: [String]) -> String {
            let widths = [32, 6, 8, 8, 8, 10, 9]
            return zip(cells, widths).enumerated().map { index, pair in
                let (cell, width) = pair
                let padding = String(repeating: " ", count: max(width - cell.count, 0))
                return index == 0 ? cell + padding : padding + cell
            }.joined(separator: " ")
        }

        private static func format(_ value: Double) -> String {
            String(format: "%.2f", value)
        }

        /// Keeps a finished measurement and says so on stderr, as the run takes a while.
        private func record(_ metric: Metric) {
            metrics.append(metric)
            let summary = metric.summary
            FileHandle.standardError.write(
                Data("==> \(metric.name): \(summary.steps) steps, mean \(Self.format(summary.meanMs)) ms\n".utf8))
        }

        private func writeLine(_ line: String) {
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }
#endif
