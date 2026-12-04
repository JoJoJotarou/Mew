import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    /// Mew is menu-bar only: launching puts its status item in the menu bar, no window.
    func testInstallsTheStatusItem() {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TESTING"] = "1"
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)"]
        app.launch()

        XCTAssertTrue(app.statusItems["MewStatusItem"].waitForExistence(timeout: 10))
    }
}
