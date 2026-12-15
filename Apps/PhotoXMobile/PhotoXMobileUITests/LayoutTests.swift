import XCTest

/// Every screen in portrait and landscape: controls on screen, tappable and
/// not covering each other. iPads are used both ways round, and the iPhone
/// Duo mostly unfolded (the test run opens it first, and this checks it).
///
/// XCUIDevice can't turn the Duo's inner screen, so on the Duo each test
/// covers the way it's held, and `mobile-sim.sh ui` runs this class there
/// twice: landscape (as it unfolds), then turned to portrait with `axe`.
final class LayoutTests: XCTestCase {
    private var deviceName: String {
        ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
    }

    private var isDuo: Bool { deviceName.contains("Duo") }

    /// The orientations to check; nil = leave it as the simulator holds it.
    private var orientations: [UIDeviceOrientation?] {
        isDuo ? [nil] : [.portrait, .landscapeLeft]
    }

    override func setUp() {
        continueAfterFailure = false
        if !isDuo { XCUIDevice.shared.orientation = .portrait }
    }

    override func tearDown() {
        if !isDuo { XCUIDevice.shared.orientation = .portrait }
    }

    private var sample: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample")
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        for (i, screen) in XCUIScreen.screens.enumerated() {
            let shot = XCTAttachment(screenshot: screen.screenshot())
            shot.name = "layout-\(name)-\(deviceName)-screen\(i)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    /// Sets the orientation, waits until the window has turned, and names
    /// the window's shape.
    @MainActor @discardableResult
    private func rotate(_ app: XCUIApplication, _ orientation: UIDeviceOrientation?) -> String {
        guard let orientation else {
            let f = app.windows.firstMatch.frame
            return f.width > f.height ? "landscape" : "portrait"
        }
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch
        let wantWide = orientation.isLandscape
        for _ in 0 ..< 40 {
            let f = window.frame
            if (f.width > f.height) == wantWide { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let f = window.frame
        XCTAssertEqual(f.width > f.height, wantWide, "window didn't turn \(orientation.isLandscape ? "landscape" : "portrait"): \(f)")
        Thread.sleep(forTimeInterval: 0.5) // let the layout settle after the turn
        return wantWide ? "landscape" : "portrait"
    }

    /// Each control exists, is tappable, lies inside the window and doesn't
    /// overlap any other listed control.
    @MainActor
    private func checkControls(_ app: XCUIApplication, _ ids: [String], _ where: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        var frames: [(String, CGRect)] = []
        for id in ids {
            let e = element(app, id)
            XCTAssertTrue(e.waitForExistence(timeout: 5), "\(id) missing (\(`where`))", file: file, line: line)
            XCTAssertTrue(e.isHittable, "\(id) not tappable (\(`where`))", file: file, line: line)
            let f = e.frame
            XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(id) \(f) outside window \(window) (\(`where`))", file: file, line: line)
            for (other, g) in frames where f.intersection(g).width > 1 && f.intersection(g).height > 1 {
                XCTFail("\(id) \(f) overlaps \(other) \(g) (\(`where`))", file: file, line: line)
            }
            frames.append((id, f))
        }
    }

    /// The Duo's tests are meant for its inner screen: fail rather than
    /// quietly test the folded outer one.
    @MainActor
    private func checkDuoIsOpen(_ app: XCUIApplication) {
        guard isDuo else { return }
        let f = app.windows.firstMatch.frame
        XCTAssertGreaterThan(min(f.width, f.height), 600, "the Duo is folded (window \(f)); the test run should open it")
    }

    @MainActor
    func testStartScreenBothWays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 10))
        checkDuoIsOpen(app)
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["start.openFolder", "start.demo", "start.version"], "start \(name)")
            screenshot(app, "start-\(name)")
        }
    }

    @MainActor
    func testLabsBothWays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXLabsFolder", "synthetic:5"]
        app.launch()
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        checkDuoIsOpen(app)
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        XCTAssertTrue(element(app, "labs.run").waitForExistence(timeout: 5))
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["labs.done", "labs.folder", "labs.chooseFolder", "labs.run", "labs.check"], "labs \(name)")
            screenshot(app, "labs-\(name)")
        }
    }

    @MainActor
    func testGridBothWays() throws {
        let app = XCUIApplication()
        // With a filter on and its bar open, so the header carries every
        // control it can.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:40", "-PhotoXFixtureDated", "YES",
                               "-PhotoXFixtureScores", "mixed", "-PhotoXFilter", "5,3", "-PhotoXFilterDays", "2026-12-05",
                               "-PhotoXFilterBar", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        checkDuoIsOpen(app)
        for o in orientations {
            let name = rotate(app, o)
            // The bar scrolls sideways on narrow screens: its first buttons.
            checkControls(app, ["shoot.close", "location.chip", "grid.settings", "grid.filter", "shoot.stats",
                                "shoot.shown", "filter.days", "filter.kind.rejected", "filter.kind.unrated"], "grid \(name)")
            XCTAssertTrue(element(app, "grid.tile.DSC00001").isHittable, "first tile (grid \(name))")
            screenshot(app, "grid-\(name)")
        }
    }

    /// Viewer, details panel and left-handed mode, both ways round, and a
    /// turn while viewing keeps the photo and fits it to the new window.
    @MainActor
    func testViewerBothWays() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        for leftHanded in [false, true] {
            if !isDuo { XCUIDevice.shared.orientation = .portrait }
            let app = XCUIApplication()
            // Argument-domain default: applies to this launch only, never saved.
            app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path,
                                   "-leftHanded", leftHanded ? "YES" : "NO"]
            app.launch()
            checkDuoIsOpen(app)
            let tile = element(app, "grid.tile.DSC04176")
            XCTAssertTrue(tile.waitForExistence(timeout: 30))
            tile.tap()
            XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
            let hand = leftHanded ? "left" : "right"
            // sample/ is read-only, so the reason shows above the buttons.
            let controls = ["viewer.close", "viewer.details", "viewer.share", "viewer.info", "viewer.exposure",
                            "score.pill", "rating.star", "rating.label", "rating.reject",
                            "rating.blockedReason"]
            for o in orientations {
                let name = rotate(app, o)
                let window = app.windows.firstMatch.frame
                checkControls(app, controls, "viewer \(name) \(hand)")
                let star = element(app, "rating.star").frame.midX
                if leftHanded {
                    XCTAssertLessThan(star, window.midX, "left-handed buttons (\(name))")
                } else {
                    XCTAssertGreaterThan(star, window.midX, "right-handed buttons (\(name))")
                }
                XCTAssertTrue(element(app, "viewer.info").label.hasPrefix("DSC04176"), "same photo after turning (\(name))")
                // Fitted: the image fills one side of the window and stays inside it.
                let image = element(app, "viewer.image").frame
                XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(image), "image \(image) inside \(window) (\(name))")
                screenshot(app, "viewer-\(name)-\(hand)")

                app.buttons["viewer.details"].tap()
                let panel = element(app, "details.panel")
                XCTAssertTrue(panel.waitForExistence(timeout: 5))
                Thread.sleep(forTimeInterval: 0.6) // the photo shrinks with the panel
                checkControls(app, ["details.rawToggle", "details.afToggle", "details.exposureToggle", "viewer.settings",
                                    "rating.star", "rating.label", "rating.reject", "score.pill",
                                    "rating.blockedReason", "viewer.close", "viewer.details", "viewer.exposure"],
                              "details \(name) \(hand)")
                // Docked, as in Photos: the photo and its controls sit beside
                // the panel, never under it.
                let p = panel.frame
                for id in ["viewer.image", "viewer.info", "viewer.exposure", "viewer.close", "viewer.details", "viewer.share",
                           "rating.star", "rating.label", "rating.reject", "score.pill", "rating.blockedReason"] {
                    let f = element(app, id).frame
                    let overlap = f.intersection(p)
                    XCTAssertFalse(overlap.width > 1 && overlap.height > 1, "\(id) \(f) under the details panel \(p) (\(name) \(hand))")
                }
                // Docked at an edge (its glass runs on under the home
                // indicator or the camera, outside this frame).
                if p.width > window.width - 140 {
                    XCTAssertGreaterThan(p.maxY, window.maxY - 40, "panel docked at the bottom (\(name))")
                    XCTAssertLessThanOrEqual(p.height, window.height / 2 + 1, "at most half the window (\(name))")
                } else {
                    XCTAssertTrue(p.minX < window.minX + 70 || p.maxX > window.maxX - 70, "panel docked at a side (\(name))")
                    XCTAssertGreaterThan(p.height, window.height - 80, "side panel full height (\(name))")
                }
                screenshot(app, "details-\(name)-\(hand)")
                app.buttons["viewer.details"].tap()
                XCTAssertTrue(element(app, "details.panel").waitForNonExistence(timeout: 3))
            }
            app.terminate()
        }
    }

    /// The largest text size the app is checked at: every screen's controls
    /// stay on screen, tappable and apart (the text size setting, set for
    /// this launch only).
    @MainActor
    func testLargeTextBothWays() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path, "-textSize", "accessibility3",
                               "-PhotoXFilter", "rejected,unrated,1,2,3,4,5", "-PhotoXFilterBar", "YES"]
        app.launch()
        checkDuoIsOpen(app)
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 30))
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["shoot.close", "location.chip", "grid.settings", "grid.filter", "shoot.stats", "shoot.shown",
                                "filter.days"],
                          "large text grid \(name)")
            screenshot(app, "large-grid-\(name)")
        }
        if !isDuo { rotate(app, .portrait) }
        let tile = element(app, "grid.tile.DSC04176")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["viewer.close", "viewer.details", "viewer.share", "viewer.info", "viewer.exposure", "viewer.position",
                                "score.pill", "rating.star", "rating.label", "rating.reject", "rating.blockedReason"],
                          "large text viewer \(name)")
            screenshot(app, "large-viewer-\(name)")
            app.buttons["viewer.details"].tap()
            XCTAssertTrue(element(app, "details.panel").waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.6)
            checkControls(app, ["details.rawToggle", "details.afToggle", "details.exposureToggle", "viewer.settings",
                                "rating.star", "rating.reject", "viewer.close", "viewer.details"],
                          "large text details \(name)")
            screenshot(app, "large-details-\(name)")
            app.buttons["viewer.details"].tap()
            XCTAssertTrue(element(app, "details.panel").waitForNonExistence(timeout: 3))
        }
    }
}
