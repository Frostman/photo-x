import XCTest

/// The viewer's filmstrip on the bursts fixture (24 photos; DSC00002–05
/// are a burst of 4).
final class FilmstripTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureBursts", "YES"] + extra
        app.launch()
        return app
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    private func snapshotSays(_ text: String, _ snapshot: XCUIElement) -> Bool {
        let seen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", text), object: snapshot)
        return XCTWaiter.wait(for: [seen], timeout: 5) == .completed
    }

    /// Opens the viewer on `stem` and returns the strip.
    @MainActor
    private func open(_ app: XCUIApplication, _ stem: String) -> XCUIElement {
        let tile = app.descendants(matching: .any)["grid.tile.\(stem)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20), "shoot never opened")
        tile.tap()
        let strip = app.descendants(matching: .any)["viewer.filmstrip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "no filmstrip in the viewer")
        return strip
    }

    @MainActor
    private func waitFor(_ stem: String, _ app: XCUIApplication) -> Bool {
        let info = app.descendants(matching: .any)["viewer.info"]
        let seen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", stem), object: info)
        return XCTWaiter.wait(for: [seen], timeout: 5) == .completed
    }

    /// On by default, in the middle of the bottom row on an iPad and above
    /// it on an iPhone; a tap on the tile right of the photo goes there.
    @MainActor
    func testTheStripShowsAndATapGoesThere() throws {
        let app = launch()
        let strip = open(app, "DSC00003")
        XCTAssertEqual(strip.value as? String, "photo 3 of 24")
        // The bottom row's buttons; on the Duo, where they're the column's
        // items, its position pill.
        let close = app.descendants(matching: .any)[app.barColumn == nil ? "viewer.close" : "viewer.position"]
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if device.contains("iPad Pro") {
            XCTAssertGreaterThan(strip.frame.minX, close.frame.maxX, "an iPad Pro has room between the buttons")
            XCTAssertEqual(strip.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 1, "centred on the screen")
        }
        if strip.frame.minX > close.frame.maxX {
            XCTAssertEqual(strip.frame.maxY, close.frame.maxY, accuracy: 1, "between the buttons, bottoms in line")
            let pill = app.descendants(matching: .any)["viewer.position"]
            if app.barColumn == nil, app.windows.firstMatch.frame.width < 1000 {
                XCTAssertLessThan(pill.frame.maxY, close.frame.minY, "the position pill above the buttons")
            } else {
                XCTAssertEqual(pill.frame.maxY, close.frame.maxY, accuracy: 1, "the position pill's bottom too")
            }
            XCTAssertEqual(app.descendants(matching: .any)["score.pill"].frame.maxY, close.frame.maxY, accuracy: 1, "and the score pill's")
        } else {
            XCTAssertLessThanOrEqual(strip.frame.maxY, close.frame.minY, "its own row above the buttons")
        }
        shot(app, "filmstrip")
        // The photo on screen is 57 pt wide (3:2 at 38 pt), then 4 + 2 pt,
        // then the next 26 pt tile.
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 48, dy: 0)).tap()
        XCTAssertTrue(waitFor("DSC00004", app), "the tap didn't go to the next photo")
        XCTAssertEqual(strip.value as? String, "photo 4 of 24")
    }

    /// Dragging the strip to the left scrubs forward through the photos.
    @MainActor
    func testDraggingScrubs() throws {
        let app = launch()
        let strip = open(app, "DSC00003")
        let middle = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: -140, dy: 0)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        let value = strip.value as? String ?? ""
        let place = value.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        XCTAssertGreaterThan(place, 5, "a drag of 140 pt passes about 5 tiles: \(value)")
        XCTAssertTrue(waitFor(String(format: "DSC%05d", place), app), "the photo follows the strip")
    }

    /// The details panel's Filmstrip button hides it and brings it back.
    @MainActor
    func testTheDetailsButtonTurnsItOff() throws {
        let app = launch()
        let strip = open(app, "DSC00003")
        app.descendants(matching: .any)["viewer.details"].tap()
        let toggle = app.descendants(matching: .any)["details.filmstripToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "on")
        let snapshot = app.descendants(matching: .any)["test.snapshot"].firstMatch
        XCTAssertTrue(snapshotSays(#""showFilmstrip":true"#, snapshot))
        shot(app, "filmstrip-details")
        toggle.tap()
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5), "still there after turning it off")
        XCTAssertTrue(snapshotSays(#""showFilmstrip":false"#, snapshot), "the setting changed")
        toggle.tap()
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
    }

    /// Settings → Above the buttons: its own row over the position pill and
    /// buttons, the full width.
    @MainActor
    func testAboveTheButtons() throws {
        let app = launch(["-filmstripAbove", "YES"])
        let strip = open(app, "DSC00003")
        // The bottom row's buttons; on the Duo, where they're the column's
        // items, its position pill.
        let close = app.descendants(matching: .any)[app.barColumn == nil ? "viewer.close" : "viewer.position"]
        XCTAssertLessThanOrEqual(strip.frame.maxY, close.frame.minY, "above the buttons")
        XCTAssertLessThanOrEqual(strip.frame.minX, close.frame.minX + 1, "from the left edge")
        let star = app.descendants(matching: .any)["rating.star"]
        XCTAssertTrue(star.exists)
        XCTAssertLessThanOrEqual(star.frame.maxY, strip.frame.minY, "the rating buttons stay clear of it")
        shot(app, "filmstrip-above")
    }

    /// Bursts and marks both off: plain thumbnails.
    @MainActor
    func testPlainStrip() throws {
        let app = launch(["-filmstripBursts", "NO", "-filmstripMarks", "NO"])
        _ = open(app, "DSC00003")
        shot(app, "filmstrip-plain")
    }
}
