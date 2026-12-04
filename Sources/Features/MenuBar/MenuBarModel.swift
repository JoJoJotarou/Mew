import Foundation
import OSLog
import Observation
import Platform

/// The menu-bar panel's state: the route, toggles, groups, subscriptions and live traffic.
/// Proxy data comes from `PrototypeData` until the mihomo domain exists.
@Observable
public final class MenuBarModel {
    /// A second-level list, opened from its row as a flyout beside the panel: a group's
    /// nodes, 全局's nodes or the subscriptions (from the middle), or one of the bottom
    /// menu's submenus. One at a time.
    public enum Detail: Hashable, Sendable {
        case group(String)
        case global
        case subscriptions
        case menu(PanelSubmenu)

        /// Lists nodes to pick, under a search field.
        var listsNodes: Bool {
            switch self {
            case .group, .global: true
            case .subscriptions, .menu: false
            }
        }
    }

    /// What a group currently points at, resolved for one row.
    struct Pick: Equatable {
        /// Each name from the group's own pick down to the node, e.g. [机场 A, 🇭🇰…香港01丨直连].
        let path: [String]
        /// nil for DIRECT and REJECT, which have no delay to show.
        let latency: Latency?
    }

    public var scenario: PrototypeScenario = .normal {
        didSet {
            groups = PrototypeData.groups(for: scenario)
            chain = PrototypeData.chain(for: scenario)
            subscriptions = PrototypeData.subscriptions(for: scenario)
            currentSubscriptionID = subscriptions.first?.id ?? ""
            for task in updateTasks.values { task.cancel() }
            updateTasks = [:]
            updatingSubscriptionIDs = [PrototypeData.updatingSubscriptionName]
            if isStreaming { startUpdate(PrototypeData.updatingSubscriptionName) }
            detail = nil
            isGroupsExpanded = false
            globalSelection = defaultGlobalSelection
            resetNodeTests()
            warmUpTraffic()
        }
    }

    /// Each mode shows its own middle; a node flyout belongs to the mode it was opened in.
    var mode: OutboundMode = .rule {
        didSet {
            guard mode != oldValue else { return }
            if detail?.listsNodes == true { detail = nil }
            reseedExitTraffic()
        }
    }
    /// The proxy 全局 routes everything through: a node, or the relay chain.
    private(set) var globalSelection = ""
    var isSystemProxyOn = true
    /// Turned on only through `setTun(_:)`, which needs the TUN helper approved.
    private(set) var isTunOn = false
    /// Whether macOS lets the privileged helper that runs TUN run: approved in System
    /// Settings › Login Items & Extensions. A prototype flag until the helper exists.
    var isTunHelperApproved = true
    /// Opens System Settings where the TUN helper is approved; the app sets it.
    @ObservationIgnored public var openTunApproval: (() -> Void)?
    /// Counts ⌘, presses while the panel is open; the panel opens Settings on each.
    private(set) var settingsRequests = 0
    /// Whether traffic leaves through the relay chain instead of the main group.
    var isChainActive = false {
        didSet {
            guard isChainActive != oldValue else { return }
            reseedExitTraffic()
        }
    }
    private(set) var groups: [ProxyGroup] = PrototypeData.groups {
        didSet { groupsVersion &+= 1 }
    }
    private(set) var chain = PrototypeData.chain(for: .normal)
    private(set) var subscriptions: [Subscription] = PrototypeData.subscriptions(for: .normal)
    private(set) var currentSubscriptionID = PrototypeData.subscriptionName
    private(set) var updatingSubscriptionIDs: Set<String> = [PrototypeData.updatingSubscriptionName]
    /// The last delay of every node that has been tested.
    private(set) var nodeLatencies = PrototypeData.initialLatencies {
        didSet { nodeLatenciesVersion &+= 1 }
    }
    /// The nodes under test right now; each shows a spinner in its latency column.
    private(set) var testingNodes: Set<String> = []
    /// Whether a test of a whole list is running: the test button spins and waits. Stored,
    /// not derived from `testAllRemaining`, so a landing result changes it only at the end.
    private(set) var isTestingAll = false
    /// The nodes the running test-all has not heard from yet. Empty when none runs.
    @ObservationIgnored private var testAllRemaining: Set<String> = []
    /// Every node's delay as it was before the running tests began. `.latency` order sorts
    /// by it, so rows never move under the pointer while results arrive and settle once the
    /// last one is in.
    private var latenciesBeforeTests: [String: Latency]? {
        didSet { latenciesBeforeTestsVersion &+= 1 }
    }
    /// Bumped on every change of the property they follow, so the caches below can tell
    /// whether their inputs moved without comparing them.
    @ObservationIgnored private var groupsVersion = 0
    @ObservationIgnored private var nodeLatenciesVersion = 0
    @ObservationIgnored private var latenciesBeforeTestsVersion = 0
    /// Each group's index in `groups` by name, for `groupsVersion`.
    @ObservationIgnored private var groupIndexCache: (version: Int, index: [String: Int])?
    /// The open node list's rows and how many of them are nodes, for their key.
    @ObservationIgnored private var listedMembersCache: (key: ListedMembersKey, names: [String], nodeCount: Int)?
    /// A node list's node count, for the footer.
    @ObservationIgnored private var nodeCountCache: (key: NodeCountKey, count: Int)?
    /// Time on the injected clock since the model started; subscription times are on the
    /// same timeline. Refreshed every second while the panel is open.
    private(set) var now: Duration = .zero
    /// Whether 规则's group list is unfolded under its row. Folded whenever the panel opens.
    var isGroupsExpanded = false
    /// The open second-level list. Changing it clears its search and tells the panel's
    /// window owner (`onDetailChange`), which shows or hides the flyout.
    public private(set) var detail: Detail? {
        didSet {
            guard detail != oldValue else { return }
            memberQuery = ""
            onDetailChange?()
        }
    }
    /// The top of the row that opened `detail`, in the panel's coordinates; the flyout's
    /// first row lines up with it.
    @ObservationIgnored public private(set) var detailAnchor: CGFloat = 0
    /// What a click in the panel just closed, so the clicked row's own button keeps it
    /// closed instead of opening it again (`panelClickBegan`).
    @ObservationIgnored private var detailClosedByClick: Detail?
    /// Called whenever `detail` changes; the controller keeps the flyout window in step.
    @ObservationIgnored public var onDetailChange: (() -> Void)?
    /// Filters the open node flyout; cleared whenever another list opens.
    var memberQuery = ""

    /// The copy row shows "Copied" while the panel waits to close (`confirmProxyCommandCopied`).
    private(set) var isProxyCommandCopied = false
    @ObservationIgnored private var copyConfirmationTask: Task<Void, Never>?

    private(set) var samples: [TrafficSample] = []
    /// Per-exit rates from the connections, one snapshot a second.
    private(set) var exitTraffic = ExitTraffic()
    var connectionCount: Int { exitTraffic.connectionCount }
    public private(set) var isStreaming = false

    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let updater: any UpdaterService
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let timeZones: any TimeZoneLocationService
    @ObservationIgnored private var simulator = TrafficSimulator()
    @ObservationIgnored private var connections = PrototypeConnections()
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var updateTasks: [String: Task<Void, Never>] = [:]
    /// The running test runs (`startTests`), by number.
    @ObservationIgnored private var testRuns: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextTestRun = 0
    /// How many times each node has been tested, for the prototype's outcomes.
    @ObservationIgnored private var testRounds: [String: Int] = [:]
    /// Reads the time since the model started off the injected clock.
    @ObservationIgnored private let elapsed: () -> Duration
    /// 本机, looked up once: nil inside when the zone table does not list the Mac's zone.
    @ObservationIgnored private var homeLookup: GeoPoint??

    public init(platform: PlatformServices) {
        preferences = platform.preferences
        updater = platform.updater
        clock = platform.clock
        timeZones = platform.timeZones
        elapsed = Self.stopwatch(platform.clock)
        globalSelection = defaultGlobalSelection
        warmUpTraffic()
    }

    private static func stopwatch(_ clock: some Clock<Duration>) -> () -> Duration {
        let start = clock.now
        return { start.duration(to: clock.now) }
    }

    // MARK: Appearance

    public var chartStyle: ChartStyle {
        get { preferences[.chartStyle] }
        set { preferences[.chartStyle] = newValue }
    }

    public var material: PanelMaterial {
        get { preferences[.panelMaterial] }
        set { preferences[.panelMaterial] = newValue }
    }

    /// How the hero keeps its text legible over the chart. A debug comparison; release
    /// builds use the default.
    public var heroTextTreatment: HeroTextTreatment {
        get {
            #if DEBUG
                preferences[.heroTextTreatment]
            #else
                PreferenceKey<HeroTextTreatment>.heroTextTreatment.defaultValue
            #endif
        }
        set { preferences[.heroTextTreatment] = newValue }
    }

    /// How node flyouts order their rows; one choice for every group and 全局.
    var nodeOrder: NodeOrder {
        get { preferences[.nodeOrder] }
        set { preferences[.nodeOrder] = newValue }
    }

    /// The sort button's click: the next order.
    func cycleNodeOrder() {
        nodeOrder = nodeOrder.next
    }

    // MARK: Status

    public var isCoreRunning: Bool { scenario != .portConflict }
    public var availableUpdate: String? { scenario == .updateAvailable ? PrototypeData.availableUpdate : nil }
    var conflictingPort: Int? { isCoreRunning ? nil : PrototypeData.mixedPort }

    /// The latest sample, or nothing moving while the core is stopped.
    var currentTraffic: TrafficSample { isCoreRunning ? samples.last ?? .zero : .zero }

    /// Running, with connections open or ready, and no traffic worth showing over the
    /// recent snapshots.
    var isIdle: Bool { isCoreRunning && exitTraffic.isIdle }

    // MARK: Exits and locations

    /// 本机 from the system's time-zone table, looked up once and cached.
    var homePoint: GeoPoint? {
        if let cached = homeLookup { return cached }
        let resolved: GeoPoint?
        do {
            resolved = try timeZones.currentLocation().map {
                GeoPoint(longitude: $0.longitude, latitude: $0.latitude)
            }
        } catch {
            Log.menuBar.error("time-zone lookup failed: \(error.localizedDescription, privacy: .public)")
            resolved = nil
        }
        homeLookup = .some(resolved)
        return resolved
    }

    /// Which proxy each relay landing node dials through first.
    var dialers: [String: String] {
        guard let firstHop = pick(of: chain.via).path.last,
            !ProxyName.builtIns.contains(firstHop),
            firstHop != chain.exitName
        else { return [:] }
        return [chain.exitName: firstHop]
    }

    /// Every exit that moved bytes over the recent window, largest share first.
    var activeExits: [ExitShare] {
        guard isCoreRunning, !exitTraffic.isIdle else { return [] }
        return exitTraffic.exits(dialers: dialers)
    }

    /// Where an exit proxy really sits, from its `/cdn-cgi/trace` probes or its name.
    func exitLocation(of proxyName: String) -> ExitLocation {
        ExitLocation.resolve(nodeName: proxyName, attempts: PrototypeData.probes[proxyName] ?? [])
    }

    /// The proxy that stands ready while idle: the main group's pick (or the chain) in
    /// 规则, the global pick in 全局, nothing in 直连.
    var standbyExit: (name: String, via: [String])? {
        guard isCoreRunning else { return nil }
        switch mode {
        case .direct:
            return nil
        case .rule:
            if isChainActive {
                return (chain.exitName, dialers[chain.exitName].map { [$0] } ?? [])
            }
            guard let main = mainGroupName, let picked = pick(of: main).path.last,
                !ProxyName.builtIns.contains(picked)
            else { return nil }
            return (picked, [])
        case .global:
            if globalSelection == chain.name {
                return (chain.exitName, dialers[chain.exitName].map { [$0] } ?? [])
            }
            guard !globalSelection.isEmpty, !ProxyName.builtIns.contains(globalSelection) else { return nil }
            return (globalSelection, [])
        }
    }

    /// The routes the hero's flight-arc map draws: one per active remote exit, or the
    /// dashed standby route while idle.
    var mapRoutes: [MapRoute] {
        guard isCoreRunning else { return [] }
        if isIdle {
            guard let standby = standbyExit,
                let route = makeMapRoute(
                    exitName: standby.name, via: standby.via, share: 1, isStandby: true)
            else { return [] }
            return [route]
        }
        return activeExits.compactMap { exit in
            guard !exit.isDirect else { return nil }
            return makeMapRoute(exitName: exit.name, via: exit.via, share: exit.share, isStandby: false)
        }
    }

    private func makeMapRoute(exitName: String, via: [String], share: Double, isStandby: Bool) -> MapRoute? {
        let hops = (via + [exitName]).compactMap(makeMapHop)
        guard !hops.isEmpty else { return nil }
        let style: MapRoute.Style
        if isStandby {
            style = .standby
        } else {
            switch exitLocation(of: exitName) {
            case .approximate:
                style = .approximate
            case .measured(let measured) where measured.contradictsName || measured.ipAndColoDiffer:
                style = .mismatch
            case .measured(let measured) where measured.hasSeveralExits:
                style = .severalExits
            case .measured:
                style = .measured
            }
        }
        return MapRoute(hops: hops, share: share, style: style)
    }

    private func makeMapHop(_ proxyName: String) -> MapHop? {
        let location = exitLocation(of: proxyName)
        guard let point = location.point else { return nil }
        let label: String
        switch location {
        case .measured(let measured):
            label = measured.placeName
        case .approximate(let approximation):
            if let airport = approximation.guess?.airport {
                label = Places.placeName(ofAirport: airport)
            } else if let country = approximation.guess?.country {
                label = Places.countryName(country)
            } else {
                label = ProxyName.string(proxyName)
            }
        }
        return MapHop(point: point, label: label, isApproximate: location.isApproximate)
    }

    // MARK: Groups and route

    /// The group the others route through: the one listed as a member of the most other
    /// groups; on a tie, the first. 全局 starts on its pick, the relay chain dials through
    /// it, and 规则's standby route is its pick.
    var mainGroupName: String? { Self.mainGroupName(in: groups) }

    static func mainGroupName(in groups: [ProxyGroup]) -> String? {
        var best: (name: String, count: Int)?
        for group in groups {
            let count = groups.count(where: { $0.name != group.name && $0.members.contains(group.name) })
            if count > (best?.count ?? -1) { best = (group.name, count) }
        }
        return best?.name
    }

    // MARK: Global

    /// What 全局 starts on: wherever the main group points now.
    private var defaultGlobalSelection: String {
        mainGroupName.flatMap { pick(of: $0).path.last } ?? chain.name
    }

    /// Every proxy 全局 can pick, matching the query, in the chosen order: the relay chain
    /// (it is a proxy too) and each node of the current subscription, which is also the
    /// default order. Info entries never show.
    func globalMembers(matching query: String = "") -> [String] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let members = ([chain.name] + PrototypeData.nodeNames(for: scenario)).filter { name in
            !ProxyName.isInfoEntry(name) && (query.isEmpty || name.localizedCaseInsensitiveContains(query))
        }
        return ordered(members)
    }

    /// 全局's pick's delay: the chain's or the node's.
    func globalLatency(of name: String) -> Latency? {
        latency(of: name, in: nodeLatencies)
    }

    func selectGlobal(_ name: String) {
        guard globalMembers().contains(name) else {
            Log.menuBar.error("cannot select \(name, privacy: .public) in global mode")
            return
        }
        guard globalSelection != name else { return }
        globalSelection = name
        if mode == .global { reseedExitTraffic() }
    }

    /// The relay chain's delay: the first hop's, through the group it dials, plus its own.
    var chainLatency: Latency {
        chainLatency(in: nodeLatencies)
    }

    private func chainLatency(in latencies: [String: Latency]) -> Latency {
        (pick(of: chain.via).path.last.flatMap { latencies[$0] } ?? .timeout) + chain.exitLegLatency
    }

    /// Follows a group's pick through any groups it names until a node or built-in.
    func pick(of groupName: String) -> Pick {
        var path: [String] = []
        var name = groupName
        while let group = group(named: name), let next = group.selected,
            !path.contains(next), next != groupName
        {
            path.append(next)
            name = next
        }
        return Pick(path: path, latency: path.last.flatMap { nodeLatencies[$0] })
    }

    func group(named name: String) -> ProxyGroup? {
        // Reading `groups` registers it for observation, cache hit or not.
        let groups = groups
        if groupIndexCache?.version != groupsVersion {
            var index: [String: Int] = [:]
            for (offset, group) in groups.enumerated() where index[group.name] == nil {
                index[group.name] = offset
            }
            groupIndexCache = (groupsVersion, index)
        }
        return groupIndexCache?.index[name].map { groups[$0] }
    }

    func isGroup(_ name: String) -> Bool {
        group(named: name) != nil
    }

    func latency(of member: String) -> Latency? {
        latency(of: member, in: nodeLatencies)
    }

    /// A member's delay out of `latencies`: a node's own, a group's through its pick, the
    /// chain's through its first hop; nil for DIRECT, REJECT and a node never tested.
    private func latency(of member: String, in latencies: [String: Latency]) -> Latency? {
        if member == chain.name { return chainLatency(in: latencies) }
        if isGroup(member) { return pick(of: member).path.last.flatMap { latencies[$0] } }
        return latencies[member]
    }

    /// The members a person can pick, matching the query, in the chosen order. Provider
    /// info entries are left out: the subscription section shows the facts they carry.
    func selectableMembers(of group: ProxyGroup, matching query: String = "") -> [String] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let members = group.members.filter { member in
            !ProxyName.isInfoEntry(member)
                && (query.isEmpty || member.localizedCaseInsensitiveContains(query))
        }
        return ordered(members)
    }

    /// `names` in the chosen order. By delay it sorts on the delays from before the running
    /// tests began, so rows settle only when the last result is in.
    private func ordered(_ names: [String]) -> [String] {
        let latencies = latenciesBeforeTests ?? nodeLatencies
        return nodeOrder.sorted(names) { latency(of: $0, in: latencies) }
    }

    /// The open node list's rows: `detail`'s members (`selectableMembers` or
    /// `globalMembers`) matching `memberQuery`, in the chosen order. Worked out once per
    /// change of what they depend on, not per view update; a hit still reads every input,
    /// so a view calling it is observed for each of them.
    func listedMembers(of detail: Detail) -> [String] {
        listed(detail).names
    }

    /// How many of `listedMembers(of:)` are nodes: what the test button would test and
    /// what a search's footer counts.
    func listedNodeCount(of detail: Detail) -> Int {
        listed(detail).nodeCount
    }

    private func listed(_ detail: Detail) -> (names: [String], nodeCount: Int) {
        let key = ListedMembersKey(
            detail: detail,
            query: memberQuery.trimmingCharacters(in: .whitespaces),
            order: nodeOrder,
            scenario: scenario,
            groupsVersion: observedGroupsVersion,
            latencies: nodeOrder == .latency ? observedOrderLatencies : nil
        )
        if let cache = listedMembersCache, cache.key == key { return (cache.names, cache.nodeCount) }
        let names: [String]
        switch detail {
        case .group(let name): names = group(named: name).map { selectableMembers(of: $0, matching: key.query) } ?? []
        case .global: names = globalMembers(matching: key.query)
        case .subscriptions, .menu: names = []
        }
        let nodeCount = names.count(where: isNode)
        listedMembersCache = (key, names, nodeCount)
        return (names, nodeCount)
    }

    /// What `listedMembers(of:)` depends on.
    private struct ListedMembersKey: Equatable {
        let detail: Detail
        let query: String
        let order: NodeOrder
        let scenario: PrototypeScenario
        let groupsVersion: Int
        /// The delays `.latency` order sorts by; nil in the other orders, which ignore them.
        let latencies: OrderLatencies?
    }

    private enum OrderLatencies: Equatable {
        case beforeTests(version: Int)
        case current(version: Int)
    }

    /// `groupsVersion`, with `groups` read so the caller observes it.
    private var observedGroupsVersion: Int {
        _ = groups
        return groupsVersion
    }

    /// Which delays `ordered(_:)` sorts by now, read so the caller observes them: while
    /// tests run, only the snapshot from before them, so landing results change nothing.
    private var observedOrderLatencies: OrderLatencies {
        if latenciesBeforeTests != nil { return .beforeTests(version: latenciesBeforeTestsVersion) }
        _ = nodeLatencies
        return .current(version: nodeLatenciesVersion)
    }

    /// Whether a member is a node, not a group or a built-in: what a delay test measures
    /// and what a footer counts.
    func isNode(_ member: String) -> Bool {
        PrototypeData.nodes[member] != nil
    }

    /// What a click on a member does in a group: picks it, or for url-test and fallback
    /// pins it (mihomo's `fixed`), or unpins it if it is the pinned one. Load-balance
    /// takes no pick (`PUT /proxies/{group}` answers 400).
    func select(_ member: String, in groupName: String) {
        guard let index = groups.firstIndex(where: { $0.name == groupName }),
            groups[index].members.contains(member),
            !ProxyName.isInfoEntry(member),
            groups[index].kind.acceptsPick
        else {
            Log.menuBar.error("cannot select \(member, privacy: .public) in \(groupName, privacy: .public)")
            return
        }
        let before = groups[index].selected
        if groups[index].kind.pins {
            if groups[index].pinned == member {
                groups[index].pinned = nil
                groups[index].selected = automaticPick(of: groups[index])
            } else {
                groups[index].pinned = member
                groups[index].selected = member
            }
        } else {
            groups[index].selected = member
        }
        if groupName == mainGroupName, isChainActive {
            isChainActive = false
        } else if groups[index].selected != before {
            reseedExitTraffic()
        }
    }

    /// What an unpinned url-test group routes through (the fastest node) or fallback group
    /// (the first that answers), from the delays now.
    private func automaticPick(of group: ProxyGroup) -> String? {
        let nodes = group.members.filter(isNode)
        let timed = nodes.compactMap { name -> (name: String, milliseconds: Int)? in
            guard case .milliseconds(let value)? = nodeLatencies[name] else { return nil }
            return (name, value)
        }
        switch group.kind {
        case .urlTest: return timed.min { $0.milliseconds < $1.milliseconds }?.name ?? nodes.first
        case .fallback: return nodes.first { name in timed.contains { $0.name == name } } ?? nodes.first
        case .select, .loadBalance, .relay: return group.selected
        }
    }

    // MARK: Subscriptions

    var currentSubscription: Subscription? {
        subscriptions.first { $0.id == currentSubscriptionID }
    }

    func selectSubscription(_ id: String) {
        guard subscriptions.contains(where: { $0.id == id }) else {
            Log.menuBar.error("cannot switch to \(id, privacy: .public): no such subscription")
            return
        }
        currentSubscriptionID = id
    }

    func isUpdating(_ subscription: Subscription) -> Bool {
        updatingSubscriptionIDs.contains(subscription.id)
    }

    /// What the subscription row shows in place of the usage, if anything.
    func badge(for subscription: Subscription) -> SubscriptionBadge? {
        SubscriptionBadge.resolve(subscription, isUpdating: isUpdating(subscription), now: now)
    }

    /// Updates one subscription; the current one stays current.
    func updateSubscription(_ id: String) {
        guard subscriptions.contains(where: { $0.id == id }) else {
            Log.menuBar.error("cannot update \(id, privacy: .public): no such subscription")
            return
        }
        updatingSubscriptionIDs.insert(id)
        startUpdate(id)
    }

    func updateAllSubscriptions() {
        for subscription in subscriptions {
            updateSubscription(subscription.id)
        }
    }

    /// The prototype's update: waits `PrototypeData.updateDuration` on the injected clock,
    /// then succeeds. One task per subscription; a second request joins the first.
    private func startUpdate(_ id: String) {
        guard updateTasks[id] == nil else { return }
        updateTasks[id] = Task { [weak self, clock] in
            do {
                try await clock.sleep(for: PrototypeData.updateDuration)
            } catch {
                return  // Cancelled: the scenario changed.
            }
            self?.finishUpdate(id)
        }
    }

    private func finishUpdate(_ id: String) {
        updateTasks[id] = nil
        updatingSubscriptionIDs.remove(id)
        now = elapsed()
        guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[index].updatedAt = now
        subscriptions[index].failure = nil
    }

    // MARK: Delay tests

    func isTesting(_ member: String) -> Bool {
        testingNodes.contains(member)
    }

    /// Tests the nodes the open list shows: every node, or during a search only those that
    /// match it. Groups and built-ins in it are not tested. Each result lands as it arrives.
    /// The test button is disabled when there is nothing to test (`listedNodeCount`).
    func testAll(in detail: Detail) {
        guard !isTestingAll else { return }
        let names = listedMembers(of: detail).filter(isNode)
        guard !names.isEmpty else {
            Log.menuBar.error("nothing to test in \(String(describing: detail), privacy: .public)")
            return
        }
        testAllRemaining = Set(names)
        isTestingAll = true
        startTests(of: names)
    }

    /// Tests one node. It does not pick it.
    func testNode(_ name: String) {
        guard isNode(name) else {
            Log.menuBar.error("cannot test \(name, privacy: .public): not a node")
            return
        }
        startTests(of: [name])
    }

    /// The prototype's test: waits on the injected clock, staggered by place in the run,
    /// then reports what `PrototypeData.testOutcome` says; a node already under test joins
    /// the run it is in. One task per run, not per node, sleeping until each next result
    /// is due: a run of a thousand nodes costs the main thread one task, and the results
    /// due by the same moment land in one change.
    private func startTests(of names: [String]) {
        var testing = testingNodes
        var schedule: [ScheduledTest] = []
        for (index, name) in names.enumerated() where testing.insert(name).inserted {
            let outcome = PrototypeData.testOutcome(of: name, round: testRounds[name, default: 0])
            let due = PrototypeData.testDuration(placeInRun: index, outcome: outcome)
            schedule.append(ScheduledTest(due: due, name: name, outcome: outcome))
        }
        guard !schedule.isEmpty else { return }
        if latenciesBeforeTests == nil { latenciesBeforeTests = nodeLatencies }
        // One change to `testingNodes` for the whole run, not one per node.
        testingNodes = testing
        // By due time; the sort is stable, so equal times keep their place in the run.
        schedule.sort { $0.dueMilliseconds < $1.dueMilliseconds }
        let run = nextTestRun
        nextTestRun += 1
        testRuns[run] = Task { [weak self, clock] in
            await Self.perform(schedule, on: clock) { [weak self] results in
                self?.finishTests(results)
            }
            self?.testRuns[run] = nil
        }
    }

    private struct ScheduledTest {
        /// After the run's start.
        let due: Duration
        let name: String
        let outcome: Latency
        /// `due` as a plain number, worked out once, for sorting a thousand of them cheaply.
        let dueMilliseconds: Int64

        init(due: Duration, name: String, outcome: Latency) {
            self.due = due
            self.name = name
            self.outcome = outcome
            dueMilliseconds = due.components.seconds * 1000 + due.components.attoseconds / 1_000_000_000_000_000
        }
    }

    /// Sleeps until each result in `schedule` is due, then lands every result due by then.
    /// Returns early when cancelled: the scenario changed.
    private static func perform(
        _ schedule: [ScheduledTest], on clock: some Clock<Duration>, land: @MainActor ([ScheduledTest]) -> Void
    ) async {
        let start = clock.now
        var next = 0
        while next < schedule.count {
            do {
                try await clock.sleep(until: start.advanced(by: schedule[next].due), tolerance: nil)
            } catch {
                return
            }
            let elapsed = start.duration(to: clock.now)
            var due: [ScheduledTest] = []
            while next < schedule.count, schedule[next].due <= elapsed {
                due.append(schedule[next])
                next += 1
            }
            land(due)
        }
    }

    private func finishTests(_ results: [ScheduledTest]) {
        for result in results {
            testRounds[result.name, default: 0] += 1
            testAllRemaining.remove(result.name)
        }
        // One change to each, however many results land together.
        nodeLatencies.merge(results.lazy.map { ($0.name, $0.outcome) }) { _, new in new }
        testingNodes.subtract(results.lazy.map(\.name))
        if isTestingAll, testAllRemaining.isEmpty { isTestingAll = false }
        if testingNodes.isEmpty { latenciesBeforeTests = nil }
    }

    private func resetNodeTests() {
        for run in testRuns.values { run.cancel() }
        testRuns = [:]
        testRounds = [:]
        testingNodes = []
        testAllRemaining = []
        isTestingAll = false
        latenciesBeforeTests = nil
        nodeLatencies = PrototypeData.initialLatencies
    }

    // MARK: Node rows and footer

    /// What a member's second line says.
    enum MemberCaption: Equatable {
        /// mihomo's `type`, verbatim, and whether the node relays UDP.
        case node(type: String, supportsUDP: Bool)
        /// A group, or the relay chain, by how it picks.
        case group(GroupKind)
        /// DIRECT and REJECT: their name already says it.
        case none
    }

    func caption(of member: String) -> MemberCaption {
        if let node = PrototypeData.nodes[member] { return .node(type: node.type, supportsUDP: node.supportsUDP) }
        if member == chain.name { return .group(.relay) }
        if let group = group(named: member) { return .group(group.kind) }
        return .none
    }

    /// The pinned line under a node flyout's list. On the left how the group picks, how
    /// many nodes it has (or during a search, how many of them match) and whether a person
    /// fixed one; on the right the order.
    struct NodeFooter: Equatable {
        let kind: GroupKind
        let nodeCount: Int
        /// The nodes the search leaves showing; nil while nothing is searched.
        var matchCount: Int?
        let isPinned: Bool
        let order: NodeOrder

        /// The left side's pieces, in order; the first gives way when the line is too long.
        var leading: [String] {
            let count =
                if let matchCount {
                    String(localized: "\(matchCount) of \(nodeCount) nodes", bundle: .module)
                } else {
                    String(localized: "\(nodeCount) nodes", bundle: .module)
                }
            var segments = [kind.mihomoType, count]
            if isPinned { segments.append(String(localized: "Pinned", bundle: .module)) }
            return segments
        }

        var trailing: String { order.stateLabel }

        /// The whole line, for VoiceOver and tests.
        var text: String { (leading + [trailing]).joined(separator: " · ") }
    }

    /// nil for a list with no nodes to count.
    func footer(for detail: Detail) -> NodeFooter? {
        let isSearching = !memberQuery.trimmingCharacters(in: .whitespaces).isEmpty
        let matchCount = isSearching ? listedNodeCount(of: detail) : nil
        switch detail {
        case .group(let name):
            guard let group = group(named: name) else { return nil }
            return NodeFooter(
                kind: group.kind, nodeCount: nodeCount(of: detail), matchCount: matchCount,
                isPinned: group.pinned != nil, order: nodeOrder)
        case .global:
            return NodeFooter(
                kind: PrototypeData.globalKind, nodeCount: nodeCount(of: detail), matchCount: matchCount,
                isPinned: false, order: nodeOrder)
        case .subscriptions, .menu:
            return nil
        }
    }

    private struct NodeCountKey: Equatable {
        let detail: Detail
        let scenario: PrototypeScenario
        let groupsVersion: Int
    }

    /// How many nodes a node list holds, counted once per change of its members.
    private func nodeCount(of detail: Detail) -> Int {
        let key = NodeCountKey(detail: detail, scenario: scenario, groupsVersion: observedGroupsVersion)
        if let cache = nodeCountCache, cache.key == key { return cache.count }
        let count: Int
        switch detail {
        case .group(let name):
            count = group(named: name)?.members.count(where: isNode) ?? 0
        case .global:
            count = PrototypeData.nodeNames(for: scenario).count { !ProxyName.isInfoEntry($0) && isNode($0) }
        case .subscriptions, .menu:
            count = 0
        }
        nodeCountCache = (key, count)
        return count
    }

    // MARK: Second-level lists

    /// Opens a list from its row, whose top sits `anchor` below the panel's top; the
    /// same row again closes it, another row swaps it.
    func toggleDetail(_ detail: Detail, anchor: CGFloat) {
        defer { detailClosedByClick = nil }
        guard detailClosedByClick != detail else { return }
        if case .group(let name) = detail, !isGroup(name) {
            Log.menuBar.error("cannot open \(name, privacy: .public): no such group")
            return
        }
        detailAnchor = anchor
        self.detail = self.detail == detail ? nil : detail
    }

    /// Closes the open list. Returns whether one was open.
    @discardableResult
    func closeDetail() -> Bool {
        guard detail != nil else { return false }
        detail = nil
        return true
    }

    /// A click landed in the main panel: it closes the flyout, whatever it hits, before the
    /// clicked control acts. A click on the flyout's own row closes it this way too.
    public func panelClickBegan() {
        detailClosedByClick = detail
        detail = nil
    }

    /// What Esc does before it closes the panel: closes the open flyout. Returns whether
    /// one was open.
    public func goBack() -> Bool {
        closeDetail()
    }

    // MARK: Actions

    /// Starts Sparkle's check, which offers the available update when there is one.
    func checkForUpdates() {
        updater.checkForUpdates()
    }

    /// The TUN switch. Turning it on while its helper is not approved leaves it off and
    /// opens the System Settings page that approves the helper; once approved, the person
    /// turns it on again. Nothing waits for the approval.
    func setTun(_ isOn: Bool) {
        guard isOn, !isTunHelperApproved else {
            isTunOn = isOn
            return
        }
        guard let openTunApproval else {
            Log.menuBar.fault("TUN helper needs approval, but nothing opens System Settings")
            return
        }
        openTunApproval()
    }

    /// ⌘, while the panel is open (`PanelShortcut.settings`).
    public func requestSettings() {
        settingsRequests += 1
    }

    /// How long the copy row says "Copied" before the panel closes.
    static let copyConfirmation: Duration = .milliseconds(800)

    /// The copy row confirms in place, then closes the panel after `copyConfirmation`.
    /// Does nothing while it is already confirming.
    func confirmProxyCommandCopied(thenDismiss dismiss: @escaping () -> Void) {
        guard !isProxyCommandCopied else { return }
        isProxyCommandCopied = true
        copyConfirmationTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(for: Self.copyConfirmation)
            } catch {
                return  // Cancelled: the panel closed first.
            }
            dismiss()
            self?.endCopyConfirmation()
        }
    }

    private func endCopyConfirmation() {
        copyConfirmationTask?.cancel()
        copyConfirmationTask = nil
        isProxyCommandCopied = false
    }

    /// Actions the prototype shows but has no core to run against yet.
    func runPrototypeAction(_ name: StaticString) {
        Log.menuBar.notice("prototype: \(name, privacy: .public) needs the mihomo core")
    }

    // MARK: Traffic stream

    /// Starts one sample per second on the injected clock, and any update already under
    /// way; the panel calls this on open, with the groups folded.
    public func panelDidOpen() {
        isGroupsExpanded = false
        now = elapsed()
        for id in updatingSubscriptionIDs { startUpdate(id) }
        guard streamTask == nil else { return }
        isStreaming = true
        streamTask = Task { [weak self, clock] in
            while true {
                do {
                    try await clock.sleep(for: .seconds(1))
                } catch {
                    return  // Cancelled: the panel closed.
                }
                guard let self else { return }
                self.tick()
            }
        }
    }

    /// Stops the stream and closes any open list; the panel calls this on close.
    public func panelDidClose() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        detail = nil
        isGroupsExpanded = false
        endCopyConfirmation()
    }

    func tick() {
        now = elapsed()
        let sample = isCoreRunning && scenario != .idle ? simulator.next() : .zero
        record(sample)
    }

    /// One second of the prototype's traffic through the current flows, as mihomo would
    /// report it.
    private func record(_ sample: TrafficSample) {
        let open = isCoreRunning ? connections.advance(by: sample, through: flows) : []
        exitTraffic.ingest(open, elapsed: .seconds(1))
        samples.append(exitTraffic.current)
        samples.removeFirst(max(samples.count - TrafficSimulator.historyLength, 0))
    }

    /// A minute of history for the scenario, so the panel opens on a full chart that ends
    /// on the mock's current speeds.
    private func warmUpTraffic() {
        simulator = TrafficSimulator()
        connections = PrototypeConnections()
        exitTraffic = ExitTraffic()
        samples = []
        let history = simulator.history()
        exitTraffic.ingest(isCoreRunning ? connections.advance(by: .zero, through: flows) : [], elapsed: .seconds(1))
        for sample in history {
            record(isCoreRunning && scenario != .idle ? sample : .zero)
        }
    }

    /// Re-runs the recent samples through the current `flows` without altering `samples`,
    /// so changing the mode or picking a node updates the hero's exits at once while
    /// keeping the 60-second chart history continuous.
    private func reseedExitTraffic() {
        connections = PrototypeConnections()
        exitTraffic = ExitTraffic()
        exitTraffic.ingest(isCoreRunning ? connections.advance(by: .zero, through: flows) : [], elapsed: .seconds(1))
        let count = max(exitTraffic.window, exitTraffic.idleAfter)
        for sample in samples.suffix(count) {
            let open = isCoreRunning ? connections.advance(by: sample, through: flows) : []
            exitTraffic.ingest(open, elapsed: .seconds(1))
        }
    }

    /// Where the prototype's traffic goes in the current mode, through the groups' picks.
    private var flows: [PrototypeConnections.Flow] {
        let count = scenario == .idle ? PrototypeData.idleConnections : PrototypeData.singleTargetConnections
        switch mode {
        case .direct:
            return [.init(chains: [ExitTraffic.direct], weight: 1, connections: count)]
        case .global:
            let exit = globalSelection == chain.name ? chain.exitName : globalSelection
            return [.init(chains: [exit, "GLOBAL"], weight: 1, connections: count)]
        case .rule:
            let flows = PrototypeData.ruleFlows(for: scenario)
            let total = flows.reduce(0) { $0 + $1.connections }
            return flows.compactMap { flow in
                let path = pick(of: flow.group).path
                guard var exit = path.last else { return nil }
                if isChainActive, let main = mainGroupName, flow.group == main || path.contains(main) {
                    exit = chain.exitName
                }
                // Idle keeps a few connections open, spread like the busy ones.
                let connections = max(
                    flow.connections * count / max(total, 1), scenario == .idle ? 1 : flow.connections)
                return .init(
                    chains: [exit] + path.dropLast().reversed() + [flow.group], weight: flow.weight,
                    connections: scenario == .idle ? min(connections, 2) : flow.connections)
            }
        }
    }

    // MARK: Debug shortcuts

    #if DEBUG
        public enum ShortcutModifier: Sendable {
            case command
            case option
            case control
        }

        /// ⌘1–⌘5 chart style, ⌥1–⌥4 material, ⌃1–⌃6 prototype state. Returns whether the
        /// key was one of them.
        public func handleDebugShortcut(digit: Int, modifier: ShortcutModifier) -> Bool {
            let index = digit - 1
            switch modifier {
            case .command:
                guard ChartStyle.allCases.indices.contains(index) else { return false }
                chartStyle = ChartStyle.allCases[index]
            case .option:
                guard PanelMaterial.allCases.indices.contains(index) else { return false }
                material = PanelMaterial.allCases[index]
            case .control:
                guard PrototypeScenario.allCases.indices.contains(index) else { return false }
                scenario = PrototypeScenario.allCases[index]
            }
            return true
        }
    #endif
}
