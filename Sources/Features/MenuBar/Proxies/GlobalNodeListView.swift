import DesignSystem
import Mihomo
import SwiftUI

/// Top-level `.global` flyout: one-row header (search field, sort order, test all) with no back
/// button or title, an inset hairline, and `GLOBAL`'s members ordered by `NodeOrder`.
struct GlobalNodeListView: View {
    @Bindable var model: MenuBarModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let groupName = MenuBarModel.globalGroupName
        let totalCount = model.totalMemberCount(ofGroup: groupName)
        let members = model.listedMembers(ofGroup: groupName)
        let dividerAt = model.policyDividerIndex(in: members)
        let testableCount = model.testableMemberCount(ofGroup: groupName)

        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if totalCount > 0 {
                    MemberSearchField(
                        query: $model.memberQuery,
                        memberCount: totalCount,
                        isFocused: $isSearchFocused
                    )
                    .onChange(of: model.searchFocusRequestID) { _, _ in
                        isSearchFocused = true
                    }
                } else {
                    Spacer(minLength: 0)
                }

                let isFlyoutOpen = model.keyboard.isFlyoutOpen
                let focusedID = model.keyboard.flyoutFocusedRowID
                NodeOrderButton(
                    model: model,
                    isKeyboardFocused: isFlyoutOpen && focusedID == PanelRowID.nodeHeaderSort
                )

                HeaderIconButton(
                    label: Text("Test All Delays", bundle: .module),
                    tooltip: Text("Test delay for all nodes", bundle: .module),
                    isBusy: model.isTestingAll,
                    isKeyboardFocused: isFlyoutOpen && focusedID == PanelRowID.nodeHeaderTestAll,
                    action: { model.testAll(inGroup: groupName) }
                ) {
                    Image(systemName: "bolt")
                }
                .disabled(testableCount == 0)
            }
            .padding(.leading, Metrics.gutter)
            .padding(.trailing, Metrics.gutter - HeaderButtonMetrics.outset)
            .frame(height: Metrics.rowHeight)
            .padding(.top, ProxyFlyoutLayout.topPadding)
            .padding(.bottom, ProxyFlyoutLayout.dividerSpacing)

            Hairline()

            let group = model.group(named: groupName)
            let kind = group.flatMap { ProxyGroupKind(mihomoType: $0.type) }
            ProxyMemberScrollList(
                model: model,
                groupName: groupName,
                members: members,
                dividerAt: dividerAt,
                group: group,
                isSelectable: kind?.acceptsPick ?? false
            )
        }
    }
}
