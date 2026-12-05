import Testing

@testable import MenuBarFeature

struct SubscriptionEntryTests {
    private func trailing(
        current: Bool, hovered: Bool, updating: Bool = false, held: Bool = false
    ) -> SubscriptionEntry.Trailing {
        SubscriptionEntry.trailing(
            isCurrent: current, isHovered: hovered, isUpdating: updating, heldSinceSelect: held)
    }

    @Test func checkStaysRightAfterSelectingWhileHovered() {
        #expect(trailing(current: true, hovered: true, held: true) == .check)
    }

    @Test func updateReturnsAfterHoverEndsAndComesBack() {
        #expect(trailing(current: true, hovered: false) == .check)
        #expect(trailing(current: true, hovered: true) == .update)
    }

    @Test func spinnerWinsWhileUpdating() {
        #expect(trailing(current: true, hovered: true, updating: true, held: true) == .spinner)
        #expect(trailing(current: false, hovered: true, updating: true) == .spinner)
    }

    @Test func alreadyCurrentHoveredRowShowsUpdate() {
        #expect(trailing(current: true, hovered: true) == .update)
        #expect(trailing(current: false, hovered: true) == .update)
        #expect(trailing(current: false, hovered: false) == .none)
    }
}
