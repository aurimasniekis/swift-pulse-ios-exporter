import XCTest

/// Creating zones away from the current location: by coordinates in the "new zone" screen and by tapping the map.
/// Runs with `-ui-testing` (in-memory store, collection off, so no region monitoring is started).
@MainActor
final class ZoneEditingUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testAddZoneFromSettingsWithCoordinates() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-skip-onboarding"]
        app.launch()
        app.buttons["Settings"].firstMatch.tap()  // iPad floating tab bar nests two matching buttons
        let geozones = app.staticTexts["Geozones"].firstMatch
        XCTAssertTrue(geozones.waitForExistence(timeout: 5))
        geozones.tap()
        app.buttons["zones.add"].firstMatch.tap()

        let save = app.buttons["zone.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "a new zone needs a location first")

        let name = app.textFields["zone.name"]
        name.tap()
        name.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        name.typeText("Lake house")

        let search = app.textFields["zone.search"]
        search.tap()
        search.typeText("54.9000, 23.9000\n")
        let center = app.descendants(matching: .any)["zone.center"]
        let placed = expectation(for: NSPredicate(format: "label CONTAINS '54.90000, 23.90000'"), evaluatedWith: center)
        wait(for: [placed], timeout: 5)
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(app.staticTexts["Lake house"].waitForExistence(timeout: 5), "listed after saving")
    }

    func testAddZoneByTappingTheMap() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-skip-onboarding", "-ui-seed-data"]
        app.launch()
        app.buttons["Map"].firstMatch.tap()
        let zones = app.buttons["map.zones"]
        XCTAssertTrue(zones.waitForExistence(timeout: 5))
        zones.tap()
        app.buttons["map.zones.place"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["map.placing"].waitForExistence(timeout: 5))

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()

        let save = app.buttons["zone.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the editor opens at the tapped point")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(app.navigationBars["New zone"].exists)
        save.tap()
        XCTAssertFalse(app.descendants(matching: .any)["map.placing"].exists, "placement mode ends")
        XCTAssertTrue(app.buttons["Edit zone Zone 1"].waitForExistence(timeout: 5), "the new zone is on the map")
    }
}
