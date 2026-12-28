import XCTest

/// The demo: the start screen's Demo opens a fresh run of the generated
/// demo shoot (with the tour, stopped here); ratings work; Export stops at
/// its screen; closing ends the run and keeps nothing. Checks the model
/// (test snapshot) and the screen.
final class DemoTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var folderName: String?
        var photoCount: Int?
        var rated: Int?
        var rejected: Int?
        var unsaved: Int?
        var demo: Bool?
        var unsavedElsewhere: Int?
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, timeout: TimeInterval, _ what: String, _ ok: (Snapshot) -> Bool) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let s = try snapshot(app)
            if ok(s) { return s }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let s = try snapshot(app)
        XCTFail("\(what) in \(Int(timeout)) s: \(s)")
        return s
    }

    /// The start screen's Demo, then Stop on the tour (the shoot stays open).
    @MainActor
    private func openDemo(_ app: XCUIApplication) throws -> Snapshot {
        let link = element(app, "start.demo")
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the start screen's footer offers the demo")
        link.tap()
        // The first run generates the shoot: a few seconds.
        _ = try waitFor(app, timeout: 90, "the demo didn't open") { $0.screen == "shoot" && $0.photoCount != nil }
        let stop = element(app, "demo.stop")
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "the tour runs over it")
        stop.tap()
        return try snapshot(app)
    }

    @MainActor
    func testTheDemoOpensAndClosingItKeepsNothing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXStillHints", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "start.demo").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "start.demoCard").exists, "the first-launch card is done with in UI tests")

        let opened = try openDemo(app)
        XCTAssertEqual(opened.demo, true)
        XCTAssertEqual(opened.folderName, "Demo shoot")
        XCTAssertEqual(opened.photoCount, 42)
        // It starts half culled (the generator's plan): 7 rated, 5 rejected.
        XCTAssertEqual(opened.rated, 7)
        XCTAssertEqual(opened.rejected, 5)
        let chip = element(app, "location.chip")
        XCTAssertTrue(chip.label.contains("Demo shoot") && chip.label.contains("not saved"), chip.label)

        // Rating works (written to the run's own copy) on a photo that starts unrated.
        let tile = element(app, "grid.tile.DSC00118")
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        let star = element(app, "rating.star")
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        star.tap()
        _ = try waitFor(app, timeout: 10, "the rating wasn't saved") { $0.rated == 8 && $0.unsaved == 0 }

        // Share only says what it does: no menu, no share sheet.
        let share = app.buttons["viewer.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let note = app.alerts["This is where the demo stops"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "Share stops in the demo")
        XCTAssertFalse(app.otherElements["ActivityListView"].exists)
        XCTAssertFalse(app.buttons["HIF + RAW"].exists)
        note.buttons["OK"].tap()
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
        element(app, "viewer.close").tap()

        // Export shows its screen and stops there.
        element(app, "grid.export").tap()
        let start = element(app, "export.start")
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertFalse(start.isEnabled, "the demo never exports")
        XCTAssertTrue(element(app, "export.blocked").label.contains("demo stops"), element(app, "export.blocked").label)
        element(app, "export.close").tap()

        // Closing ends the run: back to the start screen, nothing unsaved anywhere.
        element(app, "shoot.close").tap()
        let closed = try waitFor(app, timeout: 10, "the demo didn't close") { $0.screen == "start" }
        XCTAssertEqual(closed.unsavedElsewhere, 0)

        // The next run starts fresh.
        let again = try openDemo(app)
        XCTAssertEqual(again.demo, true)
        XCTAssertEqual(again.rated, 7, "a new run starts from the plan, not the last run's ratings")
    }
}
