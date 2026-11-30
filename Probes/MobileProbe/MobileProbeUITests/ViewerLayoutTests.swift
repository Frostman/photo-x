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
        XCTAssertTrue(app.staticTexts["viewer.counter"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["viewer.counter"].label, "2 / \(app.staticTexts["viewer.counter"].label.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")")
        sleep(3)   // decode
        shoot("photo", app)

        app.buttons["viewer.grid"].tap()
        XCTAssertTrue(app.buttons["grid.cell.1"].waitForExistence(timeout: 5), "Grid button didn't return to the grid")
        app.buttons["viewer.done"].tap()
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
