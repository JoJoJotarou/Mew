import DesignSystem
import Foundation
import Mihomo
import Platform
import Profiles
import Runtime

/// One place slice for the Hero segmented bar and map routes.
public struct HeroPlaceSegment: Equatable, Hashable, Sendable {
    public let place: ExitPlace
    public let share: Double

    public init(place: ExitPlace, share: Double) {
        self.place = place
        self.share = share
    }
}

/// Route drawn on the `.flightArc` map from approximate home to an active or standby exit.
public struct HeroMapRoute: Equatable, Hashable, Sendable {
    public let place: ExitPlace
    public let coordinate: GeoCoordinate
    public let share: Double
    public let isStandby: Bool

    public init(place: ExitPlace, coordinate: GeoCoordinate, share: Double, isStandby: Bool) {
        self.place = place
        self.coordinate = coordinate
        self.share = share
        self.isStandby = isStandby
    }
}

/// Resolved presentation content for `HeroView`, covering running (all 3 Q4 layouts),
/// starting, stopped, and failure alert states without repeating the mode picker.
public enum HeroHeadline: Equatable {
    case running(Running)
    case starting(title: String, subtitle: String?)
    case alert(title: String, detail: String)

    public struct Running: Equatable {
        public let title: String
        public let subtitle: String
        public let tooltip: String?
        public let todayUpload: String
        public let todayDownload: String
        public let mapRoutes: [HeroMapRoute]
        #if DEBUG
            public let todayTotal: String
            public let todayPlacesLine: String
            public let barSegments: [HeroPlaceSegment]
            public let barTooltip: String?
            public let showsSegmentedBar: Bool
        #endif
    }

    public var isAlert: Bool {
        if case .alert = self { return true }
        return false
    }

    public var isStoppedOrStarting: Bool {
        switch self {
        case .running: false
        case .starting, .alert: true
        }
    }

    public var hasSubtitle: Bool {
        switch self {
        case .running(let running):
            !running.subtitle.isEmpty
        case .starting(_, let subtitle):
            !(subtitle ?? "").isEmpty
        case .alert:
            true
        }
    }

    /// Resolves `HeroHeadline` from `MenuBarModel`'s live core state, active/standby exits,
    /// and `TrafficLedger` today totals.
    @MainActor
    public static func resolve(for model: MenuBarModel, locale: Locale = ExitPlaceInference.defaultLocale)
        -> HeroHeadline
    {
        switch model.coreState {
        case .stopped:
            return .alert(
                title: String(localized: "Core stopped", bundle: .module),
                detail: String(localized: "Start or inspect the core in Settings.", bundle: .module)
            )
        case .failed(let failure):
            return resolveFailure(failure)
        case .starting(let profile, _):
            let subtitle: String? =
                switch profile {
                case .standby:
                    String(localized: "Standby", bundle: .module)
                case .subscription(_, let name):
                    name
                }
            return .starting(
                title: String(localized: "Starting…", bundle: .module),
                subtitle: subtitle
            )
        case .running:
            return .running(resolveRunning(for: model, locale: locale))
        }
    }

    private static func resolveFailure(_ failure: CoreFailure) -> HeroHeadline {
        switch failure {
        case .process(.portInUse(let port, _)):
            let portText = String(port)
            return .alert(
                title: String(localized: "Port \(portText) is in use", bundle: .module),
                detail: String(
                    localized: "Quit the app using the port, or change it in Settings.",
                    bundle: .module
                )
            )
        case .samePort, .invalidPort:
            return .alert(
                title: String(localized: "Invalid port configuration", bundle: .module),
                detail: String(localized: "Check ports and logs in Settings.", bundle: .module)
            )
        case .profileReadFailed, .compositionFailed:
            return .alert(
                title: String(localized: "Profile failed to load", bundle: .module),
                detail: String(localized: "Check ports and logs in Settings.", bundle: .module)
            )
        case .process, .verificationFailed:
            return .alert(
                title: String(localized: "Core failed to start", bundle: .module),
                detail: String(localized: "Check ports and logs in Settings.", bundle: .module)
            )
        }
    }

    @MainActor
    private static func resolveRunning(for model: MenuBarModel, locale: Locale) -> Running {
        let formatter = ByteCountStyle(locale: locale)
        let today = model.todayTraffic
        let todayUpload = formatter.format(Int64(today.upload))
        let todayDownload = formatter.format(Int64(today.download))

        let exitResolution = resolveExits(for: model, locale: locale)
        #if DEBUG
            let todayTotal = formatter.format(Int64(today.total))
            let todayPlaces = groupByPlace(todayByExit: model.todayByExit, locale: locale)

            let barSource: [HeroPlaceSegment]
            if exitResolution.activeSegments.count >= 2 {
                barSource = exitResolution.activeSegments
            } else if todayPlaces.count >= 2 {
                barSource = todayPlaces
            } else {
                barSource = exitResolution.activeSegments
            }

            let summaryNames: [String]
            if exitResolution.activeSegments.count >= 2 {
                summaryNames = exitResolution.activeSegments.prefix(3).map(\.place.displayName)
            } else if todayPlaces.count >= 2 {
                summaryNames = todayPlaces.prefix(3).map(\.place.displayName)
            } else {
                summaryNames = [exitResolution.title]
            }

            let placesText = summaryNames.joined(separator: " · ")
            let todayPlacesLine = String(localized: "Today · \(placesText)", bundle: .module)

            let showsSegmentedBar = model.outboundMode == .rule && barSource.count >= 2
            let barSegments = showsSegmentedBar ? Array(barSource.prefix(3)) : []
            let barTooltip: String? =
                if !barSegments.isEmpty {
                    barSegments
                        .map { "\($0.place.displayName) \(Int(($0.share * 100).rounded()))%" }
                        .joined(separator: " · ")
                } else {
                    exitResolution.tooltip
                }

            return Running(
                title: exitResolution.title,
                subtitle: exitResolution.subtitle,
                tooltip: exitResolution.tooltip,
                todayUpload: todayUpload,
                todayDownload: todayDownload,
                mapRoutes: exitResolution.mapRoutes,
                todayTotal: todayTotal,
                todayPlacesLine: todayPlacesLine,
                barSegments: barSegments,
                barTooltip: barTooltip,
                showsSegmentedBar: showsSegmentedBar
            )
        #else
            return Running(
                title: exitResolution.title,
                subtitle: exitResolution.subtitle,
                tooltip: exitResolution.tooltip,
                todayUpload: todayUpload,
                todayDownload: todayDownload,
                mapRoutes: exitResolution.mapRoutes
            )
        #endif
    }

    private struct ExitResolution {
        let title: String
        let subtitle: String
        let tooltip: String?
        let activeSegments: [HeroPlaceSegment]
        let mapRoutes: [HeroMapRoute]
    }

    @MainActor
    private static func resolveExits(for model: MenuBarModel, locale: Locale) -> ExitResolution {
        switch model.outboundMode {
        case .direct:
            return directResolution()
        case .global:
            let node = model.activeExitShares.first?.name ?? model.standbyExitName
            return singleExitResolution(
                nodeName: node,
                isStandby: model.activeExitShares.isEmpty,
                locale: locale
            )
        case .rule:
            let active = model.activeExitShares
            guard !active.isEmpty else {
                return singleExitResolution(
                    nodeName: model.standbyExitName,
                    isStandby: true,
                    locale: locale
                )
            }
            let grouped = groupByPlace(activeShares: active, locale: locale)
            guard let top = grouped.first else {
                return singleExitResolution(
                    nodeName: model.standbyExitName,
                    isStandby: true,
                    locale: locale
                )
            }
            let others = grouped.dropFirst().prefix(2).map(\.place.displayName)
            let subtitle: String
            if top.place.isDirect {
                subtitle =
                    others.isEmpty
                    ? String(localized: "Traffic goes direct", bundle: .module)
                    : others.joined(separator: " · ")
            } else if others.isEmpty {
                subtitle =
                    top.place.isInferred
                    ? String(localized: "Guessed from node name", bundle: .module)
                    : String(localized: "Location not measured", bundle: .module)
            } else {
                let compactMarker =
                    top.place.isInferred
                    ? String(localized: "Guessed", bundle: .module)
                    : String(localized: "Unmeasured", bundle: .module)
                subtitle = ([compactMarker] + others).joined(separator: " · ")
            }
            let breakdown =
                active
                .map { "\(Int(($0.share * 100).rounded()))%  \(ProxyName.string($0.name))" }
                .joined(separator: "\n")
            let tooltip: String
            if !top.place.isDirect, !others.isEmpty {
                let note =
                    top.place.isInferred
                    ? String(localized: "Guessed from node name", bundle: .module)
                    : String(localized: "Location not measured", bundle: .module)
                tooltip = "\(note)\n\(breakdown)"
            } else {
                tooltip = breakdown
            }
            let routes = grouped.prefix(3).compactMap { segment -> HeroMapRoute? in
                guard let coordinate = segment.place.coordinate else { return nil }
                return HeroMapRoute(
                    place: segment.place,
                    coordinate: coordinate,
                    share: segment.share,
                    isStandby: false
                )
            }
            return ExitResolution(
                title: top.place.displayName,
                subtitle: subtitle,
                tooltip: tooltip,
                activeSegments: grouped,
                mapRoutes: routes
            )
        }
    }

    private static func directResolution() -> ExitResolution {
        let title = ProxyName.string(ExitTraffic.direct)
        let subtitle = String(localized: "Traffic goes direct", bundle: .module)
        return ExitResolution(
            title: title,
            subtitle: subtitle,
            tooltip: nil,
            activeSegments: [],
            mapRoutes: []
        )
    }

    private static func singleExitResolution(
        nodeName: String?,
        isStandby: Bool,
        locale: Locale
    ) -> ExitResolution {
        guard let nodeName, !nodeName.isEmpty else {
            return ExitResolution(
                title: String(localized: "Standby", bundle: .module),
                subtitle: String(localized: "No active profile", bundle: .module),
                tooltip: nil,
                activeSegments: [],
                mapRoutes: []
            )
        }
        if nodeName == ExitTraffic.direct {
            return directResolution()
        }
        let place = ExitPlaceInference.infer(from: nodeName, locale: locale)
        let subtitle =
            place.isInferred
            ? String(localized: "Guessed from node name", bundle: .module)
            : String(localized: "Location not measured", bundle: .module)
        let routes: [HeroMapRoute] =
            if let coordinate = place.coordinate {
                [HeroMapRoute(place: place, coordinate: coordinate, share: 1, isStandby: isStandby)]
            } else {
                []
            }
        return ExitResolution(
            title: place.displayName,
            subtitle: subtitle,
            tooltip: ProxyName.string(nodeName),
            activeSegments: [HeroPlaceSegment(place: place, share: 1)],
            mapRoutes: routes
        )
    }

    private static func groupByPlace(activeShares: [ExitShare], locale: Locale) -> [HeroPlaceSegment] {
        var merged: [HeroPlaceSegment] = []
        for exit in activeShares {
            let place = ExitPlaceInference.infer(from: exit.name, locale: locale)
            if let index = merged.firstIndex(where: { $0.place.displayName == place.displayName }) {
                let existing = merged[index]
                let preferredPlace = existing.place.coordinate != nil ? existing.place : place
                merged[index] = HeroPlaceSegment(place: preferredPlace, share: existing.share + exit.share)
            } else {
                merged.append(HeroPlaceSegment(place: place, share: exit.share))
            }
        }
        return merged.sorted { $0.share > $1.share }
    }

    private static func groupByPlace(todayByExit: [String: TrafficBytes], locale: Locale) -> [HeroPlaceSegment] {
        let totalBytes = todayByExit.values.reduce(0) { $0 + max($1.total, 0) }
        guard totalBytes > 0 else { return [] }
        var byDisplay: [String: (place: ExitPlace, bytes: Int)] = [:]
        for (exitName, bytes) in todayByExit where bytes.total > 0 {
            let place = ExitPlaceInference.infer(from: exitName, locale: locale)
            if let existing = byDisplay[place.displayName] {
                let preferredPlace = existing.place.coordinate != nil ? existing.place : place
                byDisplay[place.displayName] = (preferredPlace, existing.bytes + bytes.total)
            } else {
                byDisplay[place.displayName] = (place, bytes.total)
            }
        }
        return byDisplay.values
            .map { HeroPlaceSegment(place: $0.place, share: Double($0.bytes) / Double(totalBytes)) }
            .sorted { $0.share > $1.share }
    }
}
