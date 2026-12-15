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
        let status = app.descendants(matching: .any)["delivery.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let delivered = expectation(for: NSPredicate(format: "label CONTAINS 'Up to date'"), evaluatedWith: status)
        wait(for: [delivered], timeout: 15)  // seeded events went through recorder → queue → worker → transport

        app.buttons["Events"].firstMatch.tap()  // iPad floating tab bar nests two matching buttons
        XCTAssertTrue(app.staticTexts["Counters"].waitForExistence(timeout: 5))

        // Events are inspectable: open the newest recorded event and find its JSON body.
        let row = app.buttons.matching(identifier: "event.row").firstMatch
        if !row.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let payload = app.staticTexts["event.payload"]
        for _ in 0..<4 where !payload.exists { app.swipeUp() }
        XCTAssertTrue(payload.waitForExistence(timeout: 5))
        XCTAssertTrue(payload.label.contains("\"schema\" : \"pulse-ios-exporter/event\""))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["Map"].firstMatch.tap()  // iPad floating tab bar nests two matching buttons
        XCTAssertTrue(app.buttons["map.zones"].waitForExistence(timeout: 5))

        app.buttons["Settings"].firstMatch.tap()  // iPad floating tab bar nests two matching buttons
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
        app.buttons["Settings"].firstMatch.tap()  // iPad floating tab bar nests two matching buttons
        app.buttons["settings.endpoint"].tap()
        let url = app.textFields["endpoint.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 5))
        url.tap()
        url.typeText("http://pulse.example.com/api/v1/publish/evt.ios.device.telemetry.x")
        app.buttons["endpoint.save"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'https'")).firstMatch.waitForExistence(timeout: 5))
    }
}
