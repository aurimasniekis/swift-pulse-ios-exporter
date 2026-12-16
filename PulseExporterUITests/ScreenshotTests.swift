import XCTest

/// Captures the README screenshots from the demo data (`-ui-seed-data`: a synthetic walk in Vilnius, no network).
/// Skipped unless `PULSE_SCREENSHOTS=1` is passed to the test runner:
///
///     TEST_RUNNER_PULSE_SCREENSHOTS=1 xcodebuild test -only-testing:PulseExporterUITests/ScreenshotTests …
///
/// Screenshots are attached to the result bundle; `scripts/screenshots.sh` exports them to `docs/images`.
@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PULSE_SCREENSHOTS"] == "1", "screenshots not requested")
        continueAfterFailure = false
    }

    func testCaptureScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-skip-onboarding", "-ui-seed-data"]
        app.launch()
        let status = app.descendants(matching: .any)["delivery.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Up to date'"), evaluatedWith: status)], timeout: 15)
        capture(app, "dashboard")

        app.buttons["Map"].firstMatch.tap()
        XCTAssertTrue(app.buttons["map.zones"].waitForExistence(timeout: 5))
        sleep(3)  // map tiles
        capture(app, "map")

        app.buttons["map.zones"].tap()
        app.buttons["New zone…"].firstMatch.tap()
        let search = app.textFields["zone.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let name = app.textFields["zone.name"]
        name.tap()
        name.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        name.typeText("Old Town")
        search.tap()
        search.typeText("54.68110, 25.28750\n")
        sleep(3)  // map tiles
        capture(app, "zone-editor")
        app.buttons["Cancel"].firstMatch.tap()

        app.buttons["Events"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Counters"].waitForExistence(timeout: 5))
        capture(app, "events")
        let row = app.buttons.matching(identifier: "event.row").firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let payload = app.staticTexts["event.payload"]
        for _ in 0..<6 where !payload.isHittable { app.swipeUp() }
        XCTAssertTrue(payload.waitForExistence(timeout: 5))
        capture(app, "event-detail")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
