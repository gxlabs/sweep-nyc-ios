import CoreLocation
import XCTest

/// Drives the real app against live city data: park, pick a side, see the reminder card.
final class ParkFlowUITests: XCTestCase {
    private let shots = ProcessInfo.processInfo.environment["SHOTS_DIR"]

    private func shot(_ name: String) {
        guard let shots else { return }
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: shots).appendingPathComponent("\(name).png"))
    }

    private func allowSystemAlert() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow While Using App", "Allow"] {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 2) { button.tap(); return }
        }
    }

    /// The App Store screenshot of the zoomed-out map: ticket risk by area.
    func testZoomedOutScreenshot() {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 40.7831, longitude: -73.9712))
        let app = XCUIApplication()
        app.launchArguments = ["-sweep.state.v1", ""]
        app.launch()
        allowSystemAlert()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        sleep(4)
        map.pinch(withScale: 0.3, velocity: -1)
        sleep(2)
        map.pinch(withScale: 0.45, velocity: -1)
        sleep(2)
        map.pinch(withScale: 0.6, velocity: -1)
        XCTAssertTrue(app.staticTexts["Average by area. Zoom in for blocks."].waitForExistence(timeout: 10))
        sleep(5)
        shot("zoomed-out")
    }

    /// A driver outside the city starts on New York; following their own location says the app is city-only.
    func testOutsideTheCity() {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 14.5995, longitude: 120.9842))   // Manila
        defer { XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 40.7831, longitude: -73.9712)) }
        let app = XCUIApplication()
        app.launchArguments = ["-sweep.state.v1", ""]
        app.launch()
        allowSystemAlert()

        let park = app.buttons["Park here"]
        XCTAssertTrue(park.waitForExistence(timeout: 15))
        sleep(4)
        let message = app.staticTexts["Only available in New York City"]
        XCTAssertFalse(message.exists)
        shot("outside-1-start")

        app.descendants(matching: .any)["locate"].firstMatch.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        XCTAssertFalse(park.exists)
        shot("outside-2-message")

        app.buttons["Back to New York City"].tap()
        XCTAssertTrue(park.waitForExistence(timeout: 15))
        XCTAssertFalse(message.exists)
    }

    func testParkPickSideAndSeeReminder() {
        let app = XCUIApplication()
        app.launchArguments = ["-sweep.state.v1", ""]
        app.launch()
        allowSystemAlert()

        let park = app.buttons["Park here"]
        XCTAssertTrue(park.waitForExistence(timeout: 10))
        sleep(5)
        shot("1-empty")
        park.tap()
        allowSystemAlert()

        // The side comes from the pin: there is no list to pick from.

        let moveBy = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Move by' OR label BEGINSWITH 'Cleaning now'")).firstMatch
        XCTAssertTrue(moveBy.waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["Pick your side"].exists)
        sleep(2)
        shot("3-parked")

        // Pan away from the car: the card follows the centre pin, with a way back.
        let map = app.maps.firstMatch
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.1, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45)))
        let back = app.buttons["Back to my car"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        sleep(3)
        shot("3b-explore")
        back.tap()
        XCTAssertTrue(moveBy.waitForExistence(timeout: 10))

        // Swipe the panel up for the block's full ticket data.
        moveBy.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        let more = app.staticTexts["Tickets per year"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), "swiping the panel up should show more")
        shot("3d-expanded")
        app.buttons["Schedule"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label ENDSWITH 'suspensions to Calendar'")).firstMatch.exists, "the calendar links live in Settings only")
        shot("3e-schedule")
        app.buttons["Done"].tap()
        sleep(1)
        moveBy.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.tabBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        sleep(1)
        XCTAssertFalse(more.exists)

        // Tap a coloured line: its ticket data opens. Try a few points around the car's own curb.
        let details = app.staticTexts["Tickets per year"]
        for offset in [CGVector(dx: 0.47, dy: 0.402), CGVector(dx: 0.455, dy: 0.397), CGVector(dx: 0.5, dy: 0.415)] {
            sleep(2)
            map.coordinate(withNormalizedOffset: offset).tap()
            if details.waitForExistence(timeout: 6) { break }
        }
        XCTAssertTrue(details.exists, "tapping a line should open its ticket data")
        sleep(1)
        shot("3c-block-details")
        // Drag the sheet away by its title.
        details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        sleep(2)
        XCTAssertFalse(details.exists, "the block sheet should be dismissed")

        // The legend drills down into other ticket types.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ticket risk'")).firstMatch.tap()
        let hydrants = app.buttons["Fire hydrants"]
        XCTAssertTrue(hydrants.waitForExistence(timeout: 5))
        shot("3f-legend-menu")
        hydrants.tap()
        XCTAssertTrue(app.staticTexts["Fire hydrants: tickets a week"].waitForExistence(timeout: 5))

        // Zoomed out a couple of levels, the lines stay on.
        map.pinch(withScale: 0.35, velocity: -1)
        sleep(4)
        shot("3g-hydrants-zoomed-out")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ticket risk'")).firstMatch.tap()
        app.buttons["Street cleaning"].tap()
        // All ticket types together, and all year instead of this season.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ticket risk'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["All tickets"].waitForExistence(timeout: 5))
        app.buttons["All tickets"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ticket risk'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["All year"].waitForExistence(timeout: 5))
        app.buttons["All year"].tap()
        XCTAssertTrue(app.staticTexts["All tickets a week, all year"].waitForExistence(timeout: 5))
        shot("3i-all-tickets-all-year")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ticket risk'")).firstMatch.tap()
        app.buttons["Street cleaning"].tap()
        sleep(3)
        shot("3h-cleaning-zoomed-out")
        // Further out again: whole neighbourhoods, lines still on.
        map.pinch(withScale: 0.3, velocity: -1)
        sleep(4)
        shot("3j-wide")

        app.tabBars.buttons["Settings"].tap()
        sleep(2)
        shot("4-settings")
        // The About page: who made it, that it is free, and its links.
        app.swipeUp()
        app.buttons["About"].tap()
        XCTAssertTrue(app.staticTexts["Sweep NYC"].waitForExistence(timeout: 5))
        shot("4b-about")
        app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Source code'")).firstMatch.waitForExistence(timeout: 5))
        shot("4c-about-bottom")
        app.tabBars.buttons["Tickets"].tap()
        sleep(1)
        shot("5-tickets")
    }
}
