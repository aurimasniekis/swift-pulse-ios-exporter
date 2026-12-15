import XCTest

/// Smoke tests. The app runs with `-ui-testing`: in-memory database and settings, an in-memory credential store and a
/// transport that accepts every event without touching the network. No permission prompts are triggered.
@MainActor
final class LaunchUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testOnboardingLeadsToDashboard() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        next.tap()
        next.tap()
        XCTAssertTrue(app.switches["toggle.collection"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["toggle.upload"].exists)
    }

    func testTabsAndSeededDelivery() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-skip-onboarding", "-ui-seed-data"]
        app.launch()
        let status = app.staticTexts["Up to date"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "seeded events are delivered through the in-app pipeline")

        app.buttons["Events"].tap()
        XCTAssertTrue(app.staticTexts["Counters"].waitForExistence(timeout: 5))

        app.buttons["Map"].tap()
        XCTAssertTrue(app.buttons["map.zones"].waitForExistence(timeout: 5))

        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["settings.endpoint"].waitForExistence(timeout: 5))
        app.buttons["settings.endpoint"].tap()
        XCTAssertTrue(app.textFields["endpoint.url"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'notarealsecret'")).firstMatch.exists,
                       "the saved credential is never displayed")
    }

    func testEndpointValidationShowsErrors() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-skip-onboarding"]
        app.launch()
        app.buttons["Settings"].tap()
        app.buttons["settings.endpoint"].tap()
        let url = app.textFields["endpoint.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 5))
        url.tap()
        url.typeText("http://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.x")
        app.buttons["endpoint.save"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'https'")).firstMatch.waitForExistence(timeout: 5))
    }
}
