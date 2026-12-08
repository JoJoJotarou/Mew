import AppKit
import Foundation
import Platform
import Testing

@testable import PlatformLive

@Suite(.timeLimit(.minutes(1)))
struct SystemLifecycleMonitorTests {
    @Test func mockEmitsEventsTracksSubscribersAndCancellations() async {
        let monitor = MockSystemLifecycleMonitor()
        #expect(monitor.subscriberCount == 0)
        #expect(monitor.totalSubscriptionCount == 0)
        #expect(monitor.cancellationCount == 0)

        let stream1 = monitor.events
        let stream2 = monitor.events
        #expect(monitor.subscriberCount == 2)
        #expect(monitor.totalSubscriptionCount == 2)

        var iter1 = stream1.makeAsyncIterator()
        let consumer2 = Task {
            var received: [SystemLifecycleEvent] = []
            for await event in stream2 {
                received.append(event)
            }
            return received
        }

        await Task.yield()
        monitor.emit(.willSleep)
        monitor.emit(.didWake)
        monitor.emit(.networkChanged(isSatisfied: true))

        #expect(await iter1.next() == .willSleep)
        #expect(await iter1.next() == .didWake)
        #expect(await iter1.next() == .networkChanged(isSatisfied: true))

        // Cancel consumer2 -> cancellationCount increments and subscriberCount drops to 1.
        consumer2.cancel()
        _ = await consumer2.value
        #expect(monitor.subscriberCount == 1)
        #expect(monitor.cancellationCount == 1)

        // Finish remaining stream cleanly.
        monitor.finish()
        #expect(await iter1.next() == nil)
        #expect(monitor.subscriberCount == 0)
        #expect(monitor.cancellationCount == 1)
    }

    @Test func shouldEmitNetworkChangeSuppressesInitialBaselineAndDuplicates() {
        let wifi = NetworkPathState(isSatisfied: true, interfaceSignature: "en0:wifi")
        let offline = NetworkPathState(isSatisfied: false, interfaceSignature: "")
        let ethernet = NetworkPathState(isSatisfied: true, interfaceSignature: "en1:wiredEthernet")
        let wifiPlusVPN = NetworkPathState(isSatisfied: true, interfaceSignature: "en0:wifi,utun3:other")

        // First NWPathMonitor callback (previous == nil) must always be suppressed.
        #expect(!LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: nil, current: wifi))
        #expect(!LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: nil, current: offline))

        // Identical subsequent snapshot must be suppressed.
        #expect(!LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: wifi, current: wifi))
        #expect(!LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: offline, current: offline))

        // Satisfied status changes must emit.
        #expect(LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: wifi, current: offline))
        #expect(LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: offline, current: wifi))

        // Interface signature changes while staying satisfied must emit.
        #expect(LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: wifi, current: ethernet))
        #expect(LiveSystemLifecycleMonitor.shouldEmitNetworkChange(previous: wifi, current: wifiPlusVPN))

        // Signature builder is order-independent and deterministic.
        let sigA = LiveSystemLifecycleMonitor.interfaceSignature(for: [
            (name: "utun3", typeLabel: "other"),
            (name: "en0", typeLabel: "wifi"),
        ])
        let sigB = LiveSystemLifecycleMonitor.interfaceSignature(for: [
            (name: "en0", typeLabel: "wifi"),
            (name: "utun3", typeLabel: "other"),
        ])
        #expect(sigA == "en0:wifi,utun3:other")
        #expect(sigA == sigB)
    }

    @Test func liveMonitorObservesSleepWakeAndCleansUpOnTermination() async {
        let center = NotificationCenter()
        let monitor = LiveSystemLifecycleMonitor(workspaceNotificationCenter: center, enablePathMonitor: false)
        #expect(monitor.activeSubscriptionCount == 0)

        let collected = Task {
            var events: [SystemLifecycleEvent] = []
            for await event in monitor.events {
                events.append(event)
                if events.count == 2 {
                    break
                }
            }
            return events
        }

        for _ in 0..<500 where monitor.activeSubscriptionCount == 0 {
            await Task.yield()
        }
        #expect(monitor.activeSubscriptionCount == 1)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)

        let events = await collected.value
        #expect(events == [.willSleep, .didWake])
        #expect(monitor.activeSubscriptionCount == 0)

        // Posting after stream termination must be a safe no-op.
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(monitor.activeSubscriptionCount == 0)
    }

    @Test func liveMonitorDeinitRemovesObserversAndFinishesStream() async {
        let center = NotificationCenter()
        var monitor: LiveSystemLifecycleMonitor? = LiveSystemLifecycleMonitor(
            workspaceNotificationCenter: center,
            enablePathMonitor: false
        )
        let stream = monitor!.events
        var iterator = stream.makeAsyncIterator()

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(await iterator.next() == .willSleep)

        // Dropping the monitor triggers deinit, removes observers, and finishes the stream.
        monitor = nil
        #expect(await iterator.next() == nil)

        // Posting after deinit must not crash or deliver anything.
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
    }
}
