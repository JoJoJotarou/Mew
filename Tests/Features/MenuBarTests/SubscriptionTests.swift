import AppKit
import Platform
import SwiftUI
import Testing

@testable import MenuBarFeature

/// The subscription row's badges, and updating and switching in the prototype.
@MainActor
struct SubscriptionTests {
    private let day: Duration = .seconds(86_400)

    private func subscription(
        failed: Bool = false, used: Double = 10, expiresIn: Duration = .seconds(30 * 86_400)
    ) -> Subscription {
        Subscription(
            name: "S", updatedAt: .seconds(-3600),
            failure: failed ? .init(reason: .timedOut, at: .seconds(-60)) : nil,
            usage: .init(usedGigabytes: used, totalGigabytes: 100, expiresAt: expiresIn, expiryDate: "12-31"))
    }

    /// Updating, then failed, then expired or expiring within 7 days, then 10% or less of
    /// the traffic left; a healthy plan shows none and keeps its usage.
    @Test func badgesFollowTheirPriority() {
        func badge(_ subscription: Subscription, updating: Bool = false) -> SubscriptionBadge? {
            SubscriptionBadge.resolve(subscription, isUpdating: updating, now: .zero)
        }
        #expect(badge(subscription()) == nil)
        #expect(badge(subscription(used: 90)) == .lowTraffic(percentLeft: 10))
        #expect(badge(subscription(used: 89.9)) == nil)
        #expect(badge(subscription(used: 94)) == .lowTraffic(percentLeft: 6))
        #expect(badge(subscription(expiresIn: day * 7)) == .expiresSoon(days: 7))
        #expect(badge(subscription(expiresIn: day * 7 + .seconds(1))) == nil)
        #expect(badge(subscription(expiresIn: .seconds(3600))) == .expiresSoon(days: 1))
        #expect(badge(subscription(used: 99, expiresIn: day * 3)) == .expiresSoon(days: 3))
        #expect(badge(subscription(used: 99, expiresIn: .zero)) == .expired)
        #expect(badge(subscription(failed: true, used: 99, expiresIn: day * 3)) == .failed)
        #expect(badge(subscription(failed: true, used: 99, expiresIn: day * 3), updating: true) == .updating)
        let noUsage = Subscription(name: "N", updatedAt: .zero, failure: nil, usage: nil)
        #expect(badge(noUsage) == nil)
    }

    /// The flyout colours a plan's end and its ring with the badge's thresholds: its date
    /// orange within 7 days, red once it ended and then worded "Expired"; its ring orange
    /// at 10% left or less and red with nothing left.
    @Test func alertsUseTheBadgeThresholds() throws {
        func usage(_ subscription: Subscription) throws -> Subscription.Usage { try #require(subscription.usage) }
        #expect(try usage(subscription()).expiryAlert(now: .zero) == nil)
        #expect(try usage(subscription(expiresIn: day * 7 + .seconds(1))).expiryAlert(now: .zero) == nil)
        #expect(try usage(subscription(expiresIn: day * 7)).expiryAlert(now: .zero) == .warning)
        #expect(try usage(subscription(expiresIn: .seconds(1))).expiryAlert(now: .zero) == .warning)
        #expect(try usage(subscription(expiresIn: .zero)).expiryAlert(now: .zero) == .critical)
        #expect(try usage(subscription(expiresIn: day)).expiryAlert(now: day * 2) == .critical)
        #expect(try usage(subscription(used: 89.9)).trafficAlert == nil)
        #expect(try usage(subscription(used: 90)).trafficAlert == .warning)
        #expect(try usage(subscription(used: 99.9)).trafficAlert == .warning)
        #expect(try usage(subscription(used: 100)).trafficAlert == .critical)
        #expect(try usage(subscription(used: 120)).trafficAlert == .critical)
        #expect(try abs(usage(subscription(used: 38.2)).fractionUsed - 0.382) < 1e-9)
    }

    /// A plan still running reads "Expires 12-31"; once it has ended the same red date
    /// reads "Expired 12-02".
    @Test func anEndedPlanIsWordedExpired() throws {
        func wording(_ subscription: Subscription, now: Duration = .zero) throws -> SubscriptionText.Expiry {
            SubscriptionText.Expiry(alert: try #require(subscription.usage).expiryAlert(now: now))
        }
        #expect(try wording(subscription()) == .runs)
        #expect(try wording(subscription(expiresIn: day * 7)) == .runs)
        #expect(try wording(subscription(expiresIn: .seconds(1))) == .runs)
        #expect(try wording(subscription(expiresIn: .zero)) == .ended)
        #expect(try wording(subscription(), now: day * 31) == .ended)
        #expect(SubscriptionText.Expiry(alert: nil) == .runs)
    }

    /// The prototype's subscriptions show every state: healthy (current), failed, updating,
    /// expiring, nearly used up.
    @Test func thePrototypeHasEveryState() {
        let model = MenuBarModel(platform: .mock())
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
        #expect(
            model.subscriptions.map(model.badge) == [
                nil, .failed, .updating, .expiresSoon(days: 3), .lowTraffic(percentLeft: 6),
            ])
        #expect(model.subscriptions[1].failure?.reason == .timedOut)
    }

    /// ↻ updates that one subscription only: it spins for the prototype's duration on the
    /// injected clock, then reads "updated just now"; the current one stays current.
    @Test func updatingOneNeitherSwitchesNorTouchesTheOthers() async throws {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        let before = model.subscriptions
        model.updateSubscription("机场 B")
        let failed = try #require(model.subscriptions.first { $0.id == "机场 B" })
        #expect(model.badge(for: failed) == .updating)
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
        await clock.waitForSleepers(1)
        clock.advance(by: PrototypeData.updateDuration)
        await waitUntilUpdated("机场 B", in: model)
        let updated = try #require(model.subscriptions.first { $0.id == "机场 B" })
        #expect(updated.failure == nil)
        #expect(updated.updatedAt == PrototypeData.updateDuration)
        #expect(model.now == PrototypeData.updateDuration)
        #expect(model.badge(for: updated) == nil)
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
        for (old, new) in zip(before, model.subscriptions) where old.id != "机场 B" {
            #expect(old == new)
        }
        #expect(model.updatingSubscriptionIDs == [PrototypeData.updatingSubscriptionName])
    }

    @Test func updateAllUpdatesEverySubscription() async {
        let clock = MockClock()
        let model = MenuBarModel(platform: .mock(clock: clock))
        model.updateAllSubscriptions()
        #expect(model.updatingSubscriptionIDs == Set(model.subscriptions.map(\.id)))
        await clock.waitForSleepers(model.subscriptions.count)
        clock.advance(by: PrototypeData.updateDuration)
        for subscription in model.subscriptions {
            await waitUntilUpdated(subscription.id, in: model)
        }
        #expect(model.subscriptions.allSatisfy { $0.failure == nil && $0.updatedAt == PrototypeData.updateDuration })
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
    }

    /// Clicking an entry switches to it; clicking the ↻ that shows on a hovered entry
    /// updates it and does not switch.
    @Test func theRefreshButtonUpdatesWithoutSwitching() throws {
        let model = MenuBarModel(platform: .mock())
        model.toggleDetail(.subscriptions, anchor: 0)
        let flyout = FlyoutHarness(
            model: model, detail: .subscriptions, maxHeight: TestScreen.thirteenInch.cap, hovering: "机场 B")
        // 机场 B is the second entry; its ↻ ends its first line at the trailing gutter.
        let entryTop = DetailList.firstRowTop + PanelMetrics.twoLineRowHeight
        let lineMid = entryTop + PanelMetrics.twoLineVerticalPadding + PanelMetrics.firstLineHeight / 2
        let refresh = PanelMetrics.flyoutWidth - PanelMetrics.gutter + RowActionButton.outset - RowActionButton.size / 2
        flyout.click(at: CGPoint(x: refresh, y: lineMid))
        #expect(model.updatingSubscriptionIDs.contains("机场 B"))
        #expect(model.currentSubscriptionID == PrototypeData.subscriptionName)
        flyout.click(at: CGPoint(x: PanelMetrics.flyoutWidth / 2, y: lineMid))
        #expect(model.currentSubscriptionID == "机场 B")
        #expect(model.detail == .subscriptions)
    }

    /// The subscription row keeps its usage or badge whole: a long name gives way first.
    /// The row's trailing side, from the usage or badge to the chevron, draws the same
    /// pixels whatever the name's length.
    @Test(arguments: [false, true])
    func aLongNameTruncatesBeforeTheUsageOrBadge(_ withBadge: Bool) throws {
        let usage = Subscription.Usage(
            usedGigabytes: withBadge ? 95 : 1.86, totalGigabytes: withBadge ? 100 : 60, expiresAt: day * 30,
            expiryDate: "12-31")
        let badge: SubscriptionBadge? = withBadge ? .lowTraffic(percentLeft: 5) : nil
        func row(_ name: String) -> some View {
            let subscription = Subscription(name: name, updatedAt: .zero, failure: nil, usage: usage)
            return ListRow(accessory: .chevron, keepsValue: true) {
                RowIcon(systemName: SubscriptionMenuRow.icon)
            } title: {
                Text(verbatim: "Subscription").font(PanelFont.row).fixedSize()
            } value: {
                SubscriptionSummary(subscription: subscription, badge: badge)
            }
            .padding(.horizontal, PanelMetrics.gutter)
            .frame(width: PanelMetrics.width, height: PanelMetrics.rowHeight)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        }
        let trailingText =
            withBadge ? "5% left" : "· " + SubscriptionText.usage(usage)
        let textWidth =
            (trailingText as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: withBadge ? 11 : 12, weight: withBadge ? .semibold : .regular)
            ]).width + (withBadge ? 14 : 0)
        // From just inside the usage's or badge's leading edge to the row's end.
        let regionWidth =
            PanelMetrics.gutter + PanelMetrics.accessoryColumn + PanelMetrics.columnSpacing + textWidth - 4
        let region = CGRect(
            x: PanelMetrics.width - regionWidth, y: 0, width: regionWidth, height: PanelMetrics.rowHeight)
        let size = CGSize(width: PanelMetrics.width, height: PanelMetrics.rowHeight)
        let short = try bitmap(row("机场 A"), size: size)
        let long = try bitmap(row("超长名字的备用订阅服务 Premium Unlimited Edition 2027"), size: size)
        #expect(pixels(short, in: region) == pixels(long, in: region))
        // The long name did give way: the space between title and usage is full of it.
        let gap = CGRect(x: 120, y: 0, width: 60, height: PanelMetrics.rowHeight)
        #expect(pixels(short, in: gap) != pixels(long, in: gap))
    }

    // MARK: Helpers

    private func waitUntilUpdated(_ id: String, in model: MenuBarModel) async {
        // The finished sleep resumes the update's task on the main actor; let it run.
        while model.updatingSubscriptionIDs.contains(id) {
            await Task.yield()
        }
    }

    private func bitmap(_ view: some View, size: CGSize) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return bitmap
    }

    /// The RGBA bytes in `rect` (points, top-left origin), row by row.
    private func pixels(_ bitmap: NSBitmapImageRep, in rect: CGRect) -> [UInt8] {
        guard let data = bitmap.bitmapData else { return [] }
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        var bytes: [UInt8] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let offset = y * bitmap.bytesPerRow + x * bitmap.samplesPerPixel
                bytes.append(contentsOf: (0..<bitmap.samplesPerPixel).map { data[offset + $0] })
            }
        }
        return bytes
    }
}
