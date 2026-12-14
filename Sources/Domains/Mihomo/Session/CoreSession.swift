import Foundation
import Observation
import os

/// Connection health of `CoreSession`'s active WebSocket streams.
public enum StreamHealth: Equatable, Sendable {
    case inactive
    case connecting
    case live
    case stalled
    case disconnected(MihomoError)
    case failed(MihomoError)
}

/// Live core state shared across UI surfaces, backed by demand-driven WebSocket streams and
/// REST actions against `MihomoClient`.
@MainActor
@Observable
public final class CoreSession {
    public enum StreamDemand: Hashable, Sendable {
        case traffic
        case connections
        case logs(LogMessage.Level)
    }

    private enum StreamKind: Sendable {
        case traffic
        case connections
        case logs
    }

    private enum TaskKey: Hashable, Sendable {
        case refresh
        case traffic
        case connections
        case logs
        case trafficStall
        case connectionsStall
    }

    private final class TaskBag: Sendable {
        private let tasks = OSAllocatedUnfairLock<[TaskKey: Task<Void, Never>]>(initialState: [:])

        func contains(_ key: TaskKey) -> Bool {
            tasks.withLock { $0[key] != nil }
        }

        func current(_ key: TaskKey) -> Task<Void, Never>? {
            tasks.withLock { $0[key] }
        }

        func set(_ task: Task<Void, Never>, for key: TaskKey) {
            let previous = tasks.withLock { state in
                let prev = state[key]
                state[key] = task
                return prev
            }
            previous?.cancel()
        }

        func clear(_ key: TaskKey) {
            _ = tasks.withLock { $0.removeValue(forKey: key) }
        }

        func cancel(_ key: TaskKey) {
            let task = tasks.withLock { $0.removeValue(forKey: key) }
            task?.cancel()
        }

        func cancelAll() {
            let active = tasks.withLock { state -> [Task<Void, Never>] in
                let values = Array(state.values)
                state.removeAll()
                return values
            }
            for task in active {
                task.cancel()
            }
        }
    }

    public private(set) var isAttached = false
    public private(set) var trafficHealth: StreamHealth = .inactive
    public private(set) var connectionsHealth: StreamHealth = .inactive
    public private(set) var logsHealth: StreamHealth = .inactive
    public private(set) var proxies: ProxySnapshot?
    public private(set) var proxyGroups: [ProxyNode] = []
    public private(set) var nodesByName: [String: ProxyNode] = [:]
    public private(set) var currentTraffic: TrafficSample = .zero
    public private(set) var trafficHistory: TrafficRingBuffer
    public private(set) var connections: [TrackedConnection] = []
    public private(set) var connectionsSnapshot: ConnectionSnapshot?
    public private(set) var activeConnectionCount = 0
    public private(set) var exitShares: [ExitShare] = []
    public private(set) var isTrafficIdle = false
    public private(set) var coreMemoryBytes = 0
    /// Buffered log lines from the single `/logs` stream subscribed at the broadest demanded
    /// level across consumers; callers filtering for a narrower level should filter locally.
    public private(set) var logs: [LogMessage] = []

    /// Aggregate health across all currently demanded streams with worst-case precedence:
    /// `.failed` > `.disconnected` > `.stalled` > `.connecting` > `.live`, or `.inactive` when
    /// detached or without active stream demands.
    public var streamHealth: StreamHealth {
        guard isAttached else { return .inactive }
        let activeHealths = [trafficHealth, connectionsHealth, logsHealth].filter { $0 != .inactive }
        guard !activeHealths.isEmpty else { return .inactive }
        if let failed = activeHealths.first(where: {
            if case .failed = $0 { true } else { false }
        }) {
            return failed
        }
        if let disconnected = activeHealths.first(where: {
            if case .disconnected = $0 { true } else { false }
        }) {
            return disconnected
        }
        if activeHealths.contains(.stalled) {
            return .stalled
        }
        if activeHealths.contains(.connecting) {
            return .connecting
        }
        if activeHealths.contains(.live) {
            return .live
        }
        return .inactive
    }

    /// Union of stream demands currently registered across all consumers.
    public var activeDemands: Set<StreamDemand> {
        demandsByConsumer.values.reduce(into: []) { $0.formUnion($1) }
    }

    @ObservationIgnored public var onTrafficSample: (@MainActor (TrafficSample) -> Void)?
    @ObservationIgnored public var onConnectionSnapshot: (@MainActor (ConnectionSnapshot) -> Void)?
    @ObservationIgnored package var onStreamUnreachable: (@MainActor () -> Void)?

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let stallTimeout: Duration
    @ObservationIgnored private let connectionsInterval: Duration
    @ObservationIgnored private let maxLogCount: Int
    @ObservationIgnored private let taskBag = TaskBag()

    @ObservationIgnored private var client: (any MihomoClient)?
    @ObservationIgnored private var streams: (any MihomoStreams)?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var trafficStreamGeneration: UInt64 = 0
    @ObservationIgnored private var connectionsStreamGeneration: UInt64 = 0
    @ObservationIgnored private var logsStreamGeneration: UInt64 = 0
    @ObservationIgnored private var activeLogLevel: LogMessage.Level?
    @ObservationIgnored private var demandsByConsumer: [String: Set<StreamDemand>] = [:]
    @ObservationIgnored private let loadSelections: @MainActor (String) -> [String: ProxySelection]
    @ObservationIgnored private let saveSelections: @MainActor (String, [String: ProxySelection]) -> Void
    @ObservationIgnored private var subscriptionID: String?
    @ObservationIgnored private var savedSelections: [String: ProxySelection] = [:]
    @ObservationIgnored private var pendingSelections: [String: ProxySelection] = [:]
    @ObservationIgnored private var selectionTask: Task<Result<Void, MihomoError>, Never>?

    /// Default ring-buffer sample count shared with the Hero traffic chart.
    public static let defaultHistoryCapacity = 72

    public init(
        clock: any Clock<Duration>,
        stallTimeout: Duration = .seconds(5),
        connectionsInterval: Duration = .seconds(1),
        historyCapacity: Int = defaultHistoryCapacity,
        maxLogCount: Int = 500,
        loadSelections: @escaping @MainActor (String) -> [String: ProxySelection] = { _ in [:] },
        saveSelections: @escaping @MainActor (String, [String: ProxySelection]) -> Void = { _, _ in }
    ) {
        self.clock = clock
        self.stallTimeout = stallTimeout
        self.connectionsInterval = connectionsInterval
        self.maxLogCount = max(1, maxLogCount)
        self.trafficHistory = TrafficRingBuffer(capacity: max(1, historyCapacity))
        self.loadSelections = loadSelections
        self.saveSelections = saveSelections
    }

    deinit {
        taskBag.cancelAll()
    }

    /// Attaches a running core's REST client and optional WebSocket streams, cleanly detaching any
    /// previous session first, then starts demanded streams and triggers an initial proxy refresh.
    public func attach(
        client: any MihomoClient, streams: (any MihomoStreams)? = nil, subscriptionID: String? = nil
    ) {
        detach()
        self.client = client
        self.streams = streams
        self.subscriptionID = subscriptionID
        savedSelections = subscriptionID.map(loadSelections) ?? [:]
        pendingSelections = savedSelections
        self.isAttached = true
        reconcileStreams()
        startRefreshProxiesTask()
    }

    /// Cancels all stream and refresh tasks and resets live core state while preserving
    /// registered consumer stream demands for a future `attach`.
    public func detach() {
        generation &+= 1
        refreshGeneration &+= 1
        bumpAllStreamGenerations()

        taskBag.cancelAll()
        // Keep the queue tail so a request ignoring cancellation finishes before a new
        // attachment sends choices to the same controller.
        selectionTask?.cancel()
        subscriptionID = nil
        savedSelections = [:]
        pendingSelections = [:]

        client = nil
        streams = nil
        isAttached = false
        activeLogLevel = nil
        trafficHealth = .inactive
        connectionsHealth = .inactive
        logsHealth = .inactive
        updateProxies(nil)
        currentTraffic = .zero
        trafficHistory.reset()
        connections = []
        connectionsSnapshot = nil
        activeConnectionCount = 0
        exitShares = []
        isTrafficIdle = false
        coreMemoryBytes = 0
        logs = []
    }

    /// Registers `demands` for `consumer`. Streams open when the first consumer demands them
    /// and close immediately when the last consumer clears demand.
    public func setDemands(_ demands: Set<StreamDemand>, for consumer: String) {
        if demands.isEmpty {
            demandsByConsumer.removeValue(forKey: consumer)
        } else {
            demandsByConsumer[consumer] = demands
        }
        reconcileStreams()
    }

    /// Removes all stream demands previously registered by `consumer`.
    public func clearDemands(for consumer: String) {
        demandsByConsumer.removeValue(forKey: consumer)
        reconcileStreams()
    }

    /// Drops and restarts all active demanded WebSocket streams without clearing registered
    /// demands, detaching the client, or discarding cached proxies, resetting connection delta
    /// baselines cleanly.
    public func reconnectStreams() {
        guard isAttached, streams != nil, !activeDemands.isEmpty else { return }
        cancelStreamTasks()
        activeLogLevel = nil
        reconcileStreams()
    }

    /// Join the initial refresh, including a replacement started while the menu opened.
    public func waitForInitialSelectionRestore() async {
        guard !savedSelections.isEmpty else { return }
        let attachment = generation
        while generation == attachment, proxies == nil, let refresh = taskBag.current(.refresh) {
            await refresh.value
        }
    }

    /// Fetches `/proxies` and updates `proxies`, `proxyGroups`, and `nodesByName`.
    public func refreshProxies() async {
        guard let task = startRefreshProxiesTask() else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Selects `proxy` in `group`, then refreshes `/proxies`.
    public func select(_ proxy: String, in group: String) async throws(MihomoError) {
        guard isAttached, let client else {
            throw .unreachable("core session is not attached")
        }
        let type = nodesByName[group]?.type
        let selection: ProxySelection = type == "URLTest" || type == "Fallback" ? .pinned(proxy) : .selected(proxy)
        try await performSelectionOperation { expectedGeneration throws(MihomoError) in
            try await client.select(proxy, in: group)
            try self.checkAttachmentGeneration(expectedGeneration)
            self.recordSelection(selection, in: group)
            try self.checkSelectionGeneration(expectedGeneration)
        }
        await refreshProxies()
    }

    /// Clears a pinned selection on `group` (`DELETE /proxies/{group}`), then refreshes `/proxies`.
    public func unpin(group: String) async throws(MihomoError) {
        guard isAttached, let client else {
            throw .unreachable("core session is not attached")
        }
        try await performSelectionOperation { expectedGeneration throws(MihomoError) in
            try await client.unpin(group: group)
            try self.checkAttachmentGeneration(expectedGeneration)
            self.recordSelection(.automatic, in: group)
            try self.checkSelectionGeneration(expectedGeneration)
        }
        await refreshProxies()
    }

    private func checkSelectionGeneration(_ expected: UInt64) throws(MihomoError) {
        guard !Task.isCancelled else { throw .cancelled }
        try checkAttachmentGeneration(expected)
    }

    private func checkAttachmentGeneration(_ expected: UInt64) throws(MihomoError) {
        guard isAttached, generation == expected else { throw .cancelled }
    }

    private func performSelectionOperation(
        _ operation: @escaping @MainActor (UInt64) async throws(MihomoError) -> Void
    ) async throws(MihomoError) {
        let previous = selectionTask
        let expectedGeneration = generation
        let task = Task { @MainActor () -> Result<Void, MihomoError> in
            _ = await previous?.value
            do throws(MihomoError) {
                try self.checkSelectionGeneration(expectedGeneration)
                try await operation(expectedGeneration)
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        selectionTask = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        try result.get()
    }

    private func recordSelection(_ selection: ProxySelection, in group: String) {
        guard let subscriptionID else { return }
        savedSelections[group] = selection
        pendingSelections.removeValue(forKey: group)
        saveSelections(subscriptionID, savedSelections)
    }

    private func restoreSelections(using snapshot: ProxySnapshot, client: any MihomoClient)
        async throws(MihomoError) -> Bool
    {
        guard !pendingSelections.isEmpty else { return false }
        var changed = false
        try await performSelectionOperation { expectedGeneration throws(MihomoError) in
            for name in self.pendingSelections.keys.sorted() {
                try self.checkSelectionGeneration(expectedGeneration)
                guard let selection = self.pendingSelections[name] else { continue }
                guard let group = snapshot.proxies[name] else {
                    self.pendingSelections.removeValue(forKey: name)
                    continue
                }
                do throws(MihomoError) {
                    if try await self.restoreSelection(selection, group: group, client: client) {
                        changed = true
                    }
                    try self.checkAttachmentGeneration(expectedGeneration)
                    self.pendingSelections.removeValue(forKey: name)
                } catch .cancelled {
                    throw .cancelled
                } catch {
                    try self.checkAttachmentGeneration(expectedGeneration)
                    if case .rejected(let status, _) = error, status == 400 || status == 404 {
                        self.pendingSelections.removeValue(forKey: name)
                    }
                    Log.mihomo.error(
                        "restoring proxy selection failed: \(String(describing: error), privacy: .private)"
                    )
                }
            }
        }
        return changed
    }

    private func restoreSelection(_ selection: ProxySelection, group: ProxyNode, client: any MihomoClient)
        async throws(MihomoError) -> Bool
    {
        let automatic = group.type == "URLTest" || group.type == "Fallback"
        switch selection {
        case .selected(let member):
            guard group.type == "Selector", group.all?.contains(member) == true, group.now != member else {
                return false
            }
            try await client.select(member, in: group.name)
        case .pinned(let member):
            guard automatic, group.all?.contains(member) == true, group.fixed != member else { return false }
            try await client.select(member, in: group.name)
        case .automatic:
            guard automatic, group.fixed != nil else { return false }
            try await client.unpin(group: group.name)
        }
        return true
    }

    /// Measures delay of a single proxy node.
    public func testDelay(of proxy: String, url: String, timeout: Duration) async throws(MihomoError) -> ProxyDelay {
        guard isAttached, let client else {
            throw .unreachable("core session is not attached")
        }
        let myGeneration = generation
        let result = try await client.delay(of: proxy, url: url, timeout: timeout)
        guard !Task.isCancelled, generation == myGeneration else {
            throw .cancelled
        }
        return result
    }

    /// Measures delays of all members in `group`.
    public func testGroupDelay(of group: String, url: String, timeout: Duration) async throws(MihomoError)
        -> GroupDelays
    {
        guard isAttached, let client else {
            throw .unreachable("core session is not attached")
        }
        let myGeneration = generation
        let result = try await client.groupDelay(of: group, url: url, timeout: timeout)
        guard !Task.isCancelled, generation == myGeneration else {
            throw .cancelled
        }
        return result
    }

    @discardableResult
    private func startRefreshProxiesTask() -> Task<Void, Never>? {
        guard isAttached, let client else { return nil }
        let myGeneration = generation
        refreshGeneration &+= 1
        let myRefreshGeneration = refreshGeneration
        taskBag.cancel(.refresh)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == myGeneration, self.refreshGeneration == myRefreshGeneration {
                    self.taskBag.clear(.refresh)
                }
            }
            do throws(MihomoError) {
                var snapshot = try await client.proxies()
                guard !Task.isCancelled, self.generation == myGeneration else { return }
                if try await self.restoreSelections(using: snapshot, client: client) {
                    snapshot = try await client.proxies()
                }
                guard !Task.isCancelled, self.generation == myGeneration,
                    self.refreshGeneration == myRefreshGeneration
                else { return }
                self.updateProxies(snapshot)
            } catch .cancelled {
                return
            } catch {
                guard !Task.isCancelled, self.generation == myGeneration else { return }
                Log.mihomo.error("refreshing proxies failed: \(String(describing: error), privacy: .private)")
            }
        }
        taskBag.set(task, for: .refresh)
        return task
    }

    private func reconcileStreams() {
        guard isAttached, let streams else {
            cancelStreamTasks()
            activeLogLevel = nil
            trafficHealth = .inactive
            connectionsHealth = .inactive
            logsHealth = .inactive
            return
        }

        let demanded = activeDemands

        if demanded.contains(.traffic) {
            if !taskBag.contains(.traffic) {
                trafficHealth = .connecting
                startTrafficStream(using: streams)
                resetStallTimer(for: .traffic)
            }
        } else {
            stopTrafficStream()
        }

        if demanded.contains(.connections) {
            if !taskBag.contains(.connections) {
                connectionsHealth = .connecting
                startConnectionsStream(using: streams)
                resetStallTimer(for: .connections)
            }
        } else {
            stopConnectionsStream()
        }

        let targetLogLevel = Self.effectiveLogLevel(from: demanded)
        if let targetLogLevel {
            if activeLogLevel != targetLogLevel || !taskBag.contains(.logs) {
                if taskBag.contains(.logs) || activeLogLevel != nil {
                    logsStreamGeneration &+= 1
                }
                taskBag.cancel(.logs)
                activeLogLevel = targetLogLevel
                logsHealth = .connecting
                startLogsStream(level: targetLogLevel, using: streams)
            }
        } else {
            stopLogsStream()
        }
    }

    private func bumpAllStreamGenerations() {
        trafficStreamGeneration &+= 1
        connectionsStreamGeneration &+= 1
        logsStreamGeneration &+= 1
    }

    private func cancelStreamTasks() {
        bumpAllStreamGenerations()
        taskBag.cancel(.traffic)
        taskBag.cancel(.connections)
        taskBag.cancel(.logs)
        taskBag.cancel(.trafficStall)
        taskBag.cancel(.connectionsStall)
    }

    private func stopTrafficStream() {
        if taskBag.contains(.traffic) || taskBag.contains(.trafficStall) || trafficHealth != .inactive {
            trafficStreamGeneration &+= 1
        }
        taskBag.cancel(.traffic)
        taskBag.cancel(.trafficStall)
        trafficHealth = .inactive
    }

    private func stopConnectionsStream() {
        if taskBag.contains(.connections) || taskBag.contains(.connectionsStall) || connectionsHealth != .inactive {
            connectionsStreamGeneration &+= 1
        }
        taskBag.cancel(.connections)
        taskBag.cancel(.connectionsStall)
        connectionsHealth = .inactive
    }

    private func stopLogsStream() {
        if taskBag.contains(.logs) || activeLogLevel != nil || logsHealth != .inactive {
            logsStreamGeneration &+= 1
        }
        taskBag.cancel(.logs)
        activeLogLevel = nil
        logsHealth = .inactive
    }

    private func startTrafficStream(using streams: any MihomoStreams) {
        let myGeneration = generation
        let myStreamGeneration = trafficStreamGeneration
        let stream = streams.traffic()
        let task = Task { [weak self] in
            await Self.consumeStream(
                stream,
                onMessage: { sample in
                    self?.handleTrafficSample(sample, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onDisconnected: { error in
                    self?.handleStreamDisconnected(
                        error, for: .traffic, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onFailed: { error in
                    self?.handleStreamFailed(
                        error, for: .traffic, generation: myGeneration, streamGeneration: myStreamGeneration)
                }
            )
        }
        taskBag.set(task, for: .traffic)
    }

    private func startConnectionsStream(using streams: any MihomoStreams) {
        let myGeneration = generation
        let myStreamGeneration = connectionsStreamGeneration
        let interval = connectionsInterval
        let stream = streams.connections(interval: interval)
        let task = Task { [weak self] in
            await Self.consumeConnectionsStream(
                stream,
                interval: interval,
                onSummary: { summary, snapshot in
                    self?.applyConnectionSummary(
                        summary, snapshot: snapshot, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onDisconnected: { error in
                    self?.handleStreamDisconnected(
                        error, for: .connections, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onFailed: { error in
                    self?.handleStreamFailed(
                        error, for: .connections, generation: myGeneration, streamGeneration: myStreamGeneration)
                }
            )
        }
        taskBag.set(task, for: .connections)
    }

    private func startLogsStream(level: LogMessage.Level, using streams: any MihomoStreams) {
        let myGeneration = generation
        let myStreamGeneration = logsStreamGeneration
        let stream = streams.logs(level: level)
        let task = Task { [weak self] in
            await Self.consumeStream(
                stream,
                onMessage: { message in
                    self?.handleLogMessage(message, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onDisconnected: { error in
                    self?.handleStreamDisconnected(
                        error, for: .logs, generation: myGeneration, streamGeneration: myStreamGeneration)
                },
                onFailed: { error in
                    self?.handleStreamFailed(
                        error, for: .logs, generation: myGeneration, streamGeneration: myStreamGeneration)
                }
            )
        }
        taskBag.set(task, for: .logs)
    }

    private func handleTrafficSample(
        _ sample: TrafficSample, generation myGeneration: UInt64, streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration,
            trafficStreamGeneration == myStreamGeneration, activeDemands.contains(.traffic)
        else { return }
        currentTraffic = sample
        trafficHistory.append(sample)
        trafficHealth = .live
        resetStallTimer(for: .traffic)
        onTrafficSample?(sample)
    }

    private func applyConnectionSummary(
        _ summary: ConnectionDeltaSummary,
        snapshot: ConnectionSnapshot,
        generation myGeneration: UInt64,
        streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration,
            connectionsStreamGeneration == myStreamGeneration, activeDemands.contains(.connections)
        else { return }
        connections = summary.connections
        connectionsSnapshot = snapshot
        activeConnectionCount = summary.activeCount
        exitShares = summary.exitShares
        isTrafficIdle = summary.isIdle
        coreMemoryBytes = summary.memory
        connectionsHealth = .live
        resetStallTimer(for: .connections)
        onConnectionSnapshot?(snapshot)
    }

    private func handleLogMessage(
        _ message: LogMessage, generation myGeneration: UInt64, streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration,
            logsStreamGeneration == myStreamGeneration, Self.effectiveLogLevel(from: activeDemands) != nil
        else { return }
        logs.append(message)
        if logs.count > maxLogCount {
            logs.removeFirst(logs.count - maxLogCount)
        }
        logsHealth = .live
    }

    private func handleStreamDisconnected(
        _ error: MihomoError,
        for kind: StreamKind,
        generation myGeneration: UInt64,
        streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration else { return }
        switch kind {
        case .traffic:
            guard trafficStreamGeneration == myStreamGeneration, activeDemands.contains(.traffic) else { return }
            taskBag.cancel(.trafficStall)
            trafficHealth = .disconnected(error)
        case .connections:
            guard connectionsStreamGeneration == myStreamGeneration, activeDemands.contains(.connections) else {
                return
            }
            taskBag.cancel(.connectionsStall)
            connectionsHealth = .disconnected(error)
        case .logs:
            guard logsStreamGeneration == myStreamGeneration, Self.effectiveLogLevel(from: activeDemands) != nil else {
                return
            }
            logsHealth = .disconnected(error)
        }
        if case .unreachable = error { onStreamUnreachable?() }
    }

    private func handleStreamFailed(
        _ error: MihomoError,
        for kind: StreamKind,
        generation myGeneration: UInt64,
        streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration else { return }
        switch kind {
        case .traffic:
            guard trafficStreamGeneration == myStreamGeneration, activeDemands.contains(.traffic) else { return }
            taskBag.cancel(.trafficStall)
            trafficHealth = .failed(error)
        case .connections:
            guard connectionsStreamGeneration == myStreamGeneration, activeDemands.contains(.connections) else {
                return
            }
            taskBag.cancel(.connectionsStall)
            connectionsHealth = .failed(error)
        case .logs:
            guard logsStreamGeneration == myStreamGeneration, Self.effectiveLogLevel(from: activeDemands) != nil else {
                return
            }
            logsHealth = .failed(error)
        }
        if case .unreachable = error { onStreamUnreachable?() }
    }

    private func resetStallTimer(for kind: StreamKind) {
        guard isAttached else { return }
        let taskKey: TaskKey
        let myStreamGeneration: UInt64
        switch kind {
        case .traffic:
            guard activeDemands.contains(.traffic) else { return }
            taskKey = .trafficStall
            myStreamGeneration = trafficStreamGeneration
        case .connections:
            guard activeDemands.contains(.connections) else { return }
            taskKey = .connectionsStall
            myStreamGeneration = connectionsStreamGeneration
        case .logs:
            return
        }

        taskBag.cancel(taskKey)
        let myGeneration = generation
        let timeout = stallTimeout
        let clock = self.clock
        let task = Task { @MainActor [weak self] in
            do {
                try await clock.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.generation == myGeneration else { return }
            self.handleStallTimeout(for: kind, generation: myGeneration, streamGeneration: myStreamGeneration)
        }
        taskBag.set(task, for: taskKey)
    }

    private func handleStallTimeout(
        for kind: StreamKind, generation myGeneration: UInt64, streamGeneration myStreamGeneration: UInt64
    ) {
        guard isAttached, !Task.isCancelled, generation == myGeneration else { return }
        switch kind {
        case .traffic:
            guard trafficStreamGeneration == myStreamGeneration, activeDemands.contains(.traffic) else { return }
            taskBag.clear(.trafficStall)
            if trafficHealth == .connecting || trafficHealth == .live {
                trafficHealth = .stalled
            }
        case .connections:
            guard connectionsStreamGeneration == myStreamGeneration, activeDemands.contains(.connections) else {
                return
            }
            taskBag.clear(.connectionsStall)
            if connectionsHealth == .connecting || connectionsHealth == .live {
                connectionsHealth = .stalled
            }
        case .logs:
            break
        }
    }

    private static func effectiveLogLevel(from demands: Set<StreamDemand>) -> LogMessage.Level? {
        let levels = demands.compactMap { demand -> LogMessage.Level? in
            guard case .logs(let level) = demand else { return nil }
            return level
        }
        guard !levels.isEmpty else { return nil }
        if levels.count == 1 {
            return levels[0]
        }
        return levels.min { $0.selectionOrderKey < $1.selectionOrderKey }
    }

    private func updateProxies(_ snapshot: ProxySnapshot?) {
        proxies = snapshot
        guard let snapshot else {
            nodesByName = [:]
            proxyGroups = []
            return
        }
        nodesByName = snapshot.proxies
        proxyGroups = Self.orderedProxyGroups(from: snapshot)
    }

    /// Excludes `GLOBAL` from `proxyGroups` (it stays in `nodesByName`) and preserves
    /// `GLOBAL.all` configuration order when present, sorting any remaining groups by name.
    private static func orderedProxyGroups(from snapshot: ProxySnapshot) -> [ProxyNode] {
        var groupsByName: [String: ProxyNode] = [:]
        for (name, node) in snapshot.proxies where node.isGroup && name != "GLOBAL" && node.name != "GLOBAL" {
            groupsByName[name] = node
        }
        guard let globalOrder = snapshot.proxies["GLOBAL"]?.all else {
            return groupsByName.values.sorted { $0.name < $1.name }
        }
        var ordered: [ProxyNode] = []
        ordered.reserveCapacity(groupsByName.count)
        for name in globalOrder {
            if let group = groupsByName.removeValue(forKey: name) {
                ordered.append(group)
            }
        }
        if !groupsByName.isEmpty {
            ordered.append(contentsOf: groupsByName.values.sorted { $0.name < $1.name })
        }
        return ordered
    }

    @concurrent
    private static func consumeStream<Message: Sendable>(
        _ stream: MihomoStream<Message>,
        onMessage: @MainActor @Sendable (Message) -> Void,
        onDisconnected: @MainActor @Sendable (MihomoError) -> Void,
        onFailed: @MainActor @Sendable (MihomoError) -> Void
    ) async {
        do {
            for try await event in stream {
                if Task.isCancelled { return }
                switch event {
                case .message(let message):
                    await onMessage(message)
                case .disconnected(let error):
                    await onDisconnected(error)
                }
            }
        } catch let error as MihomoError {
            guard !Task.isCancelled else { return }
            await onFailed(error)
        } catch {
            guard !Task.isCancelled else { return }
            await onFailed(.unreachable(String(describing: error)))
        }
    }

    @concurrent
    private static func consumeConnectionsStream(
        _ stream: MihomoStream<ConnectionSnapshot>,
        interval: Duration,
        onSummary: @MainActor @Sendable (ConnectionDeltaSummary, ConnectionSnapshot) -> Void,
        onDisconnected: @MainActor @Sendable (MihomoError) -> Void,
        onFailed: @MainActor @Sendable (MihomoError) -> Void
    ) async {
        var merger = ConnectionDeltaMerger()
        do {
            for try await event in stream {
                if Task.isCancelled { return }
                switch event {
                case .message(let snapshot):
                    let summary = merger.merge(snapshot, elapsed: interval)
                    if Task.isCancelled { return }
                    await onSummary(summary, snapshot)
                case .disconnected(let error):
                    merger.reset()
                    await onDisconnected(error)
                }
            }
        } catch let error as MihomoError {
            guard !Task.isCancelled else { return }
            await onFailed(error)
        } catch {
            guard !Task.isCancelled else { return }
            await onFailed(.unreachable(String(describing: error)))
        }
    }
}
