import AppKit
import Foundation
import Platform
import Testing
import os

@testable import PlatformLive

@Suite(.timeLimit(.minutes(1)))
struct SystemSettingsMonitorTests {
    @Test func mockTracksRunningStateTerminationAndSubscriptions() async {
        let monitor = MockSystemSettingsMonitor(isRunning: true)
        #expect(monitor.isSystemSettingsRunning)
        #expect(monitor.subscriberCount == 0)
        #expect(monitor.totalSubscriptionCount == 0)
        #expect(monitor.cancellationCount == 0)

        let stream1 = monitor.systemSettingsTerminations
        let stream2 = monitor.systemSettingsTerminations
        #expect(monitor.subscriberCount == 2)
        #expect(monitor.totalSubscriptionCount == 2)

        var iter1 = stream1.makeAsyncIterator()
        let consumer2 = Task {
            var count = 0
            for await _ in stream2 {
                count += 1
            }
            return count
        }

        await Task.yield()
        monitor.simulateTermination()
        #expect(!monitor.isSystemSettingsRunning)
        #expect(await iter1.next() != nil)

        consumer2.cancel()
        _ = await consumer2.value
        #expect(monitor.subscriberCount == 1)
        #expect(monitor.cancellationCount == 1)

        monitor.finish()
        #expect(await iter1.next() == nil)
        #expect(monitor.subscriberCount == 0)
        #expect(monitor.cancellationCount == 1)
    }

    @Test func liveMonitorFiltersTerminationsBySystemSettingsBundleIdentifierAndCleansUp() async {
        let center = NotificationCenter()
        let running = OSAllocatedUnfairLock(initialState: true)
        let bundleIDKey = "testBundleIdentifier"
        let monitor = LiveSystemSettingsMonitor(
            workspaceNotificationCenter: center,
            isRunningProvider: { running.withLock { $0 } },
            extractBundleIdentifier: { notification in
                notification.userInfo?[bundleIDKey] as? String
            }
        )
        #expect(monitor.isSystemSettingsRunning)
        #expect(monitor.activeSubscriptionCount == 0)

        let collected = Task {
            var count = 0
            for await _ in monitor.systemSettingsTerminations {
                count += 1
                if count == 1 {
                    break
                }
            }
            return count
        }

        for _ in 0..<500 where monitor.activeSubscriptionCount == 0 {
            await Task.yield()
        }
        #expect(monitor.activeSubscriptionCount == 1)

        // Unrelated app termination must be ignored.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: "com.apple.Safari"]
        )
        // Missing bundle identifier must be ignored.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: nil
        )
        await Task.yield()
        #expect(monitor.activeSubscriptionCount == 1)

        // System Settings termination wakes the stream and cleans up on break.
        running.withLock { $0 = false }
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )

        #expect(await collected.value == 1)
        #expect(!monitor.isSystemSettingsRunning)
        #expect(monitor.activeSubscriptionCount == 0)

        // Posting after stream termination is a safe no-op.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
        #expect(monitor.activeSubscriptionCount == 0)
    }

    @Test func liveMonitorDeinitRemovesObserverAndFinishesStream() async {
        let center = NotificationCenter()
        let bundleIDKey = "testBundleIdentifier"
        var monitor: LiveSystemSettingsMonitor? = LiveSystemSettingsMonitor(
            workspaceNotificationCenter: center,
            isRunningProvider: { false },
            extractBundleIdentifier: { notification in
                notification.userInfo?[bundleIDKey] as? String
            }
        )
        let stream = monitor!.systemSettingsTerminations
        var iterator = stream.makeAsyncIterator()

        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
        #expect(await iterator.next() != nil)

        monitor = nil
        #expect(await iterator.next() == nil)

        // Posting after deinit must not crash.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
    }

    @Test func liveMonitorCachesRunningStateFromLaunchAndTerminateNotificationsWithoutRepeatedPolling() {
        let center = NotificationCenter()
        let bundleIDKey = "testBundleIdentifier"
        let providerCalls = OSAllocatedUnfairLock(initialState: 0)
        var monitor: LiveSystemSettingsMonitor? = LiveSystemSettingsMonitor(
            workspaceNotificationCenter: center,
            isRunningProvider: {
                providerCalls.withLock { $0 += 1 }
                return false
            },
            extractBundleIdentifier: { notification in
                notification.userInfo?[bundleIDKey] as? String
            },
            cachesRunningState: true
        )

        #expect(providerCalls.withLock { $0 } == 1)
        #expect(monitor?.isSystemSettingsRunning == false)
        #expect(monitor?.isSystemSettingsRunning == false)
        #expect(providerCalls.withLock { $0 } == 1)

        // Unrelated app launch does not change cached state.
        center.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: "com.apple.Safari"]
        )
        #expect(monitor?.isSystemSettingsRunning == false)

        // System Settings launch flips cached state to true without calling provider again.
        center.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
        #expect(monitor?.isSystemSettingsRunning == true)
        #expect(providerCalls.withLock { $0 } == 1)

        // System Settings terminate flips cached state back to false.
        center.post(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
        #expect(monitor?.isSystemSettingsRunning == false)
        #expect(providerCalls.withLock { $0 } == 1)

        // Deinit unregisters cached observers safely.
        monitor = nil
        center.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [bundleIDKey: LiveSystemSettingsMonitor.systemSettingsBundleIdentifier]
        )
    }

    @Test func mockWaitForCancellationWakesOnTaskCancellationAndObserverCancellation() async {
        let monitor = MockSystemSettingsMonitor(isRunning: true)

        // Cancelled waiter returns false immediately without hanging.
        let cancelledWaiter = Task { await monitor.waitForCancellation() }
        cancelledWaiter.cancel()
        #expect(await cancelledWaiter.value == false)

        // Active waiter returns true when a stream consumer is cancelled.
        let stream = monitor.systemSettingsTerminations
        let consumer = Task {
            for await _ in stream {}
        }
        let waiter = Task { await monitor.waitForCancellation() }
        await Task.yield()
        consumer.cancel()
        await consumer.value
        #expect(await waiter.value == true)
        #expect(await monitor.waitForCancellation() == true)
    }
}
