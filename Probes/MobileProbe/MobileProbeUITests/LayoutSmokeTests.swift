import XCTest

/// Launches the probe in portrait and landscape on whatever simulator the
/// test runs on, records the size class the app reports, and attaches a
/// screenshot of each orientation to the result bundle.
///
/// Runs locally on simulators only (never on the Mac app, never in the
/// Tart VM). `axe rotate` covers the iPhone Duo; XCUIDevice covers the rest.
final class LayoutSmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testLaunchesInPortraitAndLandscape() {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.navigationBars["PhotoX Probe"].waitForExistence(timeout: 15),
                      "probe root view never appeared")

        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            // Let the rotation and the size-class update settle.
            let sizeClass = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", " × ")).firstMatch
            XCTAssertTrue(sizeClass.waitForExistence(timeout: 10), "size class row missing")
            let name = orientation == .portrait ? "portrait" : "landscape"
            print("PROBE-SMOKE \(name) sizeClass=\(sizeClass.label)")
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
