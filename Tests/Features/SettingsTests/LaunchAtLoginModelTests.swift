import Platform
import SettingsFeature
import Testing

@MainActor
struct LaunchAtLoginModelTests {
    private struct Refused: Error {}

    @Test(arguments: [LaunchAtLoginStatus.disabled, .enabled, .requiresApproval])
    func initReadsCurrentServiceStatus(initialStatus: LaunchAtLoginStatus) {
        let model = LaunchAtLoginModel(service: MockLaunchAtLoginService(status: initialStatus))
        #expect(model.status == initialStatus)
        #expect(!model.failed)
    }

    @Test func toggleEnablesAndDisablesLaunchAtLogin() {
        let service = MockLaunchAtLoginService(status: .disabled)
        let model = LaunchAtLoginModel(service: service)

        model.setEnabled(true)
        #expect(model.status == .enabled)
        #expect(!model.failed)
        #expect(service.status == .enabled)

        model.setEnabled(false)
        #expect(model.status == .disabled)
        #expect(!model.failed)
        #expect(service.status == .disabled)
    }

    @Test func failedChangePreservesStatusAndSetsFailed() {
        let service = MockLaunchAtLoginService(status: .disabled, failure: .failed(Refused()))
        let model = LaunchAtLoginModel(service: service)

        model.setEnabled(true)

        #expect(model.failed)
        #expect(model.status == .disabled)
    }

    @Test func subsequentSuccessfulChangeClearsFailed() {
        let service = MockLaunchAtLoginService(status: .disabled, failure: .failed(Refused()))
        let model = LaunchAtLoginModel(service: service)

        model.setEnabled(true)
        #expect(model.failed)
        #expect(model.status == .disabled)

        service.failure = nil
        model.setEnabled(true)
        #expect(!model.failed)
        #expect(model.status == .enabled)
    }

    @Test func refreshPicksUpExternalSystemSettingsChangeAndClearsFailed() {
        let service = MockLaunchAtLoginService(status: .disabled, failure: .failed(Refused()))
        let model = LaunchAtLoginModel(service: service)
        model.setEnabled(true)
        #expect(model.failed)
        #expect(model.status == .disabled)

        service.status = .requiresApproval
        model.refresh()

        #expect(model.status == .requiresApproval)
        #expect(!model.failed)
    }

    @Test func openLoginItemsSettingsForwardsToService() {
        let service = MockLaunchAtLoginService(status: .requiresApproval)
        let model = LaunchAtLoginModel(service: service)

        model.openLoginItemsSettings()

        #expect(service.openLoginItemsSettingsCallCount == 1)
    }
}
