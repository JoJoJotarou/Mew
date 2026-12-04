#if DEBUG
    import Foundation

    /// What the panel benchmark (`PanelBenchmark` in AppRoot) drives: the same calls a click
    /// on a row or the test button makes, reachable from outside the feature.
    extension MenuBarModel {
        /// The stress scenario's 1000-node group.
        public static let benchmarkGroupName = StressData.mainGroupName
        /// A short service group of the stress scenario, to swap with the long one.
        public static let benchmarkShortGroupName = "🤖 OpenAI"

        /// How many node rows have evaluated their body, in every list: each `MemberRow`
        /// body counts itself once (`MemberRow.countBody`).
        static var benchmarkRowBodies = 0

        /// `benchmarkRowBodies`, for the panel benchmark.
        public var benchmarkRowBodyCount: Int { Self.benchmarkRowBodies }

        /// Opens `detail` as its row in the middle would; 全局's list opens in 全局 mode.
        public func benchmarkOpen(_ detail: Detail, anchor: CGFloat) {
            mode = detail == .global ? .global : .rule
            if self.detail != nil { closeDetail() }
            toggleDetail(detail, anchor: anchor)
        }

        /// What a click on `detail`'s row in the panel does: the click closes the open list,
        /// then the row's button opens its own; another list's row swaps the flyout.
        public func benchmarkClick(_ detail: Detail, anchor: CGFloat) {
            panelClickBegan()
            toggleDetail(detail, anchor: anchor)
        }

        public func benchmarkClose() {
            closeDetail()
        }

        /// How many rows the list shows, unfiltered.
        public func benchmarkRowCount(of detail: Detail) -> Int {
            switch detail {
            case .group(let name): group(named: name).map { selectableMembers(of: $0).count } ?? 0
            case .global: globalMembers().count
            case .subscriptions: subscriptions.count
            case .menu(let submenu): submenu.actions(in: self).count
            }
        }

        /// The rows' ids in the order the list shows them: what its hover override matches.
        public func benchmarkRowIDs(of detail: Detail) -> [String] {
            switch detail {
            case .group(let name): group(named: name).map { selectableMembers(of: $0) } ?? []
            case .global: globalMembers()
            case .subscriptions: subscriptions.map(\.id)
            case .menu(let submenu): submenu.actions(in: self).map { "\($0)" }
            }
        }

        /// The test button above a node list.
        public func benchmarkTestAll(in detail: Detail) {
            testAll(in: detail)
        }

        /// How many nodes are still under test.
        public var benchmarkTestsRunning: Int { testingNodes.count }
    }
#endif
