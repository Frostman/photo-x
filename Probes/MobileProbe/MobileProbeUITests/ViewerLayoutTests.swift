import XCTest

/// Screenshots of the viewer in landscape and portrait, kept as test
/// attachments (`build/probe/ui-attachments`). Needs photos in the app's
/// Documents/SampleSubset (debug seed hook); skips without them.
final class ViewerLayoutTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testViewerScreenshots() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PROBE_SEED_FOLDER"] = "SampleSubset"
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        let open = app.buttons["probe.folder.0.viewer"]
        guard open.waitForExistence(timeout: 10) else {
            throw XCTSkip("no seeded folder in this simulator")
        }
        open.tap()
        XCTAssertTrue(app.staticTexts["viewer.counter"].waitForExistence(timeout: 15))

        for (orientation, name) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            XCUIDevice.shared.orientation = orientation
            sleep(3)   // rotation + decode of the first photo
            XCTAssertTrue(app.otherElements["viewer.rating"].exists || app.descendants(matching: .any)["viewer.rating"].exists)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "viewer-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.buttons["viewer.done"].tap()
    }
}
