import XCTest

/// Grid → photo → grid, with screenshots of each in landscape and portrait
/// kept as test attachments (`build/probe/ui-attachments`). Needs photos in
/// the app's Documents/SampleSubset (debug seed hook); skips without them.
final class ViewerLayoutTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testGridAndPhotoScreenshots() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PROBE_SEED_FOLDER"] = "SampleSubset"
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        let open = app.buttons["probe.folder.0.viewer"]
        guard open.waitForExistence(timeout: 10) else {
            throw XCTSkip("no seeded folder in this simulator")
        }
        open.tap()

        // Opens on the grid.
        let second = app.buttons["grid.cell.1"]
        XCTAssertTrue(second.waitForExistence(timeout: 15), "grid never appeared")
        sleep(2)   // thumbnails
        shoot("grid", app)

        // A photo, then back to the grid.
        second.tap()
        // The single-photo screen is hidden from accessibility under the grid,
        // so these only exist once the grid is gone.
        let counter = app.staticTexts["viewer.counter"]
        XCTAssertTrue(counter.waitForExistence(timeout: 15), "photo screen never appeared")
        XCTAssertTrue(counter.label.hasPrefix("2 / "), "opened the wrong photo: \(counter.label)")
        XCTAssertFalse(app.buttons["grid.cell.1"].exists, "grid still showing over the photo")
        sleep(3)   // decode
        shoot("photo", app)

        app.buttons["viewer.grid"].tap()
        XCTAssertTrue(app.buttons["grid.cell.1"].waitForExistence(timeout: 5), "Grid button didn't return to the grid")
        // The accessibility tree updates a moment after the grid appears.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: counter)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "photo screen still reachable under the grid")
        app.buttons["viewer.done"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 15), "Done didn't close the viewer")
        XCUIDevice.shared.orientation = .portrait
    }

    /// Landscape then portrait screenshots of whatever is on screen.
    private func shoot(_ what: String, _ app: XCUIApplication) {
        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = orientation
            sleep(2)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "viewer-\(what)-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
