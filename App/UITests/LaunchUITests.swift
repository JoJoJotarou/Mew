import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    func testInstallsStatusItem() {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TESTING"] = "1"
        // A fresh launch in English, not the windows of the last session.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)"]
        app.launch()

        XCTAssertTrue(app.statusItems["MewStatusItem"].waitForExistence(timeout: 10))
    }
}
