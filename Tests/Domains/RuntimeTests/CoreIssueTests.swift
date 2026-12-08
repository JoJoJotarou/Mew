import Profiles
import Runtime
import Testing

struct CoreIssueTests {
    @Test func severityOrdersBlockingHigherThanWarning() {
        #expect(CoreIssue.Severity.warning < CoreIssue.Severity.blocking)
        #expect(!(CoreIssue.Severity.blocking < CoreIssue.Severity.warning))
    }

    @Test func sortedPlacesBlockingBeforeWarningAndPreservesRelativeOrder() {
        let warn1 = CoreIssue(
            severity: .warning,
            source: .subscription,
            kind: .subscriptionLoadFailed,
            action: .openSubscriptions
        )
        let warn2 = CoreIssue(
            severity: .warning,
            source: .proxyGroup,
            kind: .activeGroupAllTimedOut(groupName: "Proxy"),
            action: nil
        )
        let block1 = CoreIssue(
            severity: .blocking,
            source: .core,
            kind: .portInUse(port: 7890),
            action: .openSettings
        )
        let block2 = CoreIssue(
            severity: .blocking,
            source: .core,
            kind: .coreStartFailed,
            action: .openSettings
        )

        let sorted = CoreIssue.sorted([warn1, block1, warn2, block2])
        #expect(sorted == [block1, block2, warn1, warn2])
    }

    @Test func fromCoreStateMapsNonFailedStatesToEmpty() {
        let ports = CorePorts(mixed: 7890, controller: 9090)
        let runningInfo = CoreRunningInfo(profile: .standby, ports: ports, mode: .rule, overrides: [])

        #expect(CoreIssue.from(coreState: .stopped).isEmpty)
        #expect(CoreIssue.from(coreState: .starting(profile: .standby, ports: ports)).isEmpty)
        #expect(CoreIssue.from(coreState: .running(runningInfo)).isEmpty)
    }

    @Test func fromCoreStateMapsEveryCoreFailureToBlockingIssue() {
        let portInUse = CoreIssue.from(coreState: .failed(.process(.portInUse(port: 7890, use: .mixed))))
        #expect(
            portInUse == [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .portInUse(port: 7890),
                    action: .openSettings
                )
            ]
        )

        let samePort = CoreIssue.from(coreState: .failed(.samePort(7890)))
        #expect(
            samePort == [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .invalidPort,
                    action: .openSettings
                )
            ]
        )

        let invalidPort = CoreIssue.from(coreState: .failed(.invalidPort(0, use: .controller)))
        #expect(
            invalidPort == [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .invalidPort,
                    action: .openSettings
                )
            ]
        )

        let readFailed = CoreIssue.from(
            coreState: .failed(.profileReadFailed(.unreadable(path: "/tmp/sub", problem: "missing")))
        )
        #expect(
            readFailed == [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .profileReadFailed,
                    action: .openSubscriptions
                )
            ]
        )

        let compFailed = CoreIssue.from(coreState: .failed(.compositionFailed(.rootNotMapping)))
        #expect(
            compFailed == [
                CoreIssue(
                    severity: .blocking,
                    source: .core,
                    kind: .profileCompositionFailed,
                    action: .openSubscriptions
                )
            ]
        )

        let processFailures: [CoreFailure] = [
            .process(.missing(.core, path: "/tmp/mihomo")),
            .process(.launchFailed("permission denied")),
            .process(.notReady(reason: "timeout", log: [])),
            .process(.exitedDuringStart(status: 1, log: [])),
            .process(.cancelled),
            .verificationFailed("mismatch"),
        ]
        for failure in processFailures {
            #expect(
                CoreIssue.from(coreState: .failed(failure)) == [
                    CoreIssue(
                        severity: .blocking,
                        source: .core,
                        kind: .coreStartFailed,
                        action: .restartCore
                    )
                ]
            )
        }
    }

    @Test func deterministicIDsDifferAcrossDistinctKindsAndTargets() {
        let pairs: [(CoreIssue, String)] = [
            (CoreIssue(severity: .blocking, source: .core, kind: .portInUse(port: 7890)), "core.portInUse.7890"),
            (CoreIssue(severity: .blocking, source: .core, kind: .portInUse(port: 7891)), "core.portInUse.7891"),
            (CoreIssue(severity: .blocking, source: .core, kind: .invalidPort), "core.invalidPort"),
            (CoreIssue(severity: .blocking, source: .core, kind: .profileReadFailed), "core.profileReadFailed"),
            (
                CoreIssue(severity: .blocking, source: .core, kind: .profileCompositionFailed),
                "core.profileCompositionFailed"
            ),
            (CoreIssue(severity: .blocking, source: .core, kind: .coreStartFailed), "core.startFailed"),
            (
                CoreIssue(severity: .blocking, source: .subscription, kind: .subscriptionLoadFailed),
                "subscription.loadFailed"
            ),
            (
                CoreIssue(
                    severity: .warning, source: .subscription, kind: .subscriptionUpdateFailed(id: "s1", name: "A")),
                "subscription.updateFailed.s1"
            ),
            (
                CoreIssue(severity: .warning, source: .subscription, kind: .subscriptionExpired(id: "s1", name: "A")),
                "subscription.expired.s1"
            ),
            (
                CoreIssue(severity: .warning, source: .subscription, kind: .subscriptionExhausted(id: "s1", name: "A")),
                "subscription.exhausted.s1"
            ),
            (
                CoreIssue(
                    severity: .warning, source: .subscription, kind: .subscriptionExpiringSoon(id: "s1", name: "A")),
                "subscription.expiringSoon.s1"
            ),
            (
                CoreIssue(
                    severity: .warning, source: .subscription, kind: .subscriptionLowTraffic(id: "s1", name: "A")),
                "subscription.lowTraffic.s1"
            ),
            (
                CoreIssue(severity: .warning, source: .proxyGroup, kind: .activeGroupAllTimedOut(groupName: "Proxy")),
                "proxyGroup.allTimedOut.Proxy"
            ),
        ]
        for (issue, expectedID) in pairs {
            #expect(issue.id == expectedID)
        }
        let ids = Set(pairs.map(\.0.id))
        #expect(ids.count == pairs.count)

        // Two separately constructed issues with the same kind produce identical IDs.
        let copyA = CoreIssue(severity: .blocking, source: .core, kind: .portInUse(port: 7890))
        let copyB = CoreIssue(severity: .blocking, source: .core, kind: .portInUse(port: 7890))
        #expect(copyA.id == copyB.id)
    }
}
