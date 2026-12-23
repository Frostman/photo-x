import XCTest

/// Launches the app with a synthetic fixture folder (no picker) and checks
/// both the model (test snapshot) and the visible start screen.
final class StartScreenTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var folderName: String?
        var photoCount: Int?
        var unrated: Int?
        var viewerStem: String?
        var viewerZoomPercent: Int?
        var viewerAFPoints: Int?
        var viewerAFFrame: Bool?
        var showAFOverlay: Bool?
        var showExposurePill: Bool?
        var detailsOpen: Bool?
        var lastViewed: String?
        var unsaved: Int?
        var detailsDrag: String?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testFixtureFolderIndexesIntoAShoot() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12"]
        app.launch()

        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 20), "shoot never opened")
        XCTAssertTrue(stats.label.contains("12 photos"), stats.label)
        XCTAssertTrue(stats.label.contains("12 unrated"), stats.label)
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00001"].exists)
        // The icon shows the kind of location; only VoiceOver says it.
        let chip = app.descendants(matching: .any)["location.chip"]
        XCTAssertTrue(chip.exists)
        XCTAssertEqual(chip.label, "PhotoXFixture-synthetic, this " + (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '· '")).firstMatch.exists)

        let s = try snapshot(app)
        XCTAssertEqual(s.screen, "shoot")
        XCTAssertEqual(s.folderName, "PhotoXFixture-synthetic")
        XCTAssertEqual(s.photoCount, 12)
        XCTAssertEqual(s.unrated, 12)
        screenshot(app, "shoot")

        app.buttons["shoot.close"].tap()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 5))
        XCTAssertEqual(try snapshot(app).screen, "start")
    }

    @MainActor
    func testCancelDuringIndexingReturnsToStart() throws {
        let app = XCUIApplication()
        // 200 photos, each read slowed to 100 ms: several seconds of indexing.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:200", "-PhotoXSlowReads", "100"]
        app.launch()
        let cancel = app.buttons["indexing.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 20), "indexing screen never showed")
        XCTAssertTrue(app.descendants(matching: .any)["indexing.count"].exists)
        screenshot(app, "indexing")
        cancel.tap()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 10))
        XCTAssertEqual(try snapshot(app).screen, "start")
        XCTAssertFalse(app.descendants(matching: .any)["shoot.stats"].exists)
    }

    @MainActor
    func testNoFixtureShowsEmptyStart() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 10))
        XCTAssertEqual(try snapshot(app).screen, "start")
        screenshot(app, "start")

        // The version opens a sheet: the full version, Copy version, Labs.
        let version = app.buttons["start.version"]
        XCTAssertTrue(version.exists)
        // Test builds carry the project's placeholder version, not git's.
        let short = String(version.label.dropFirst("Version ".count))
        XCTAssertTrue(version.label.hasPrefix("Version ") && !short.isEmpty, version.label)
        version.tap()
        let full = app.descendants(matching: .any)["about.version"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        // The footer has the version alone; the sheet has it with its commit.
        XCTAssertFalse(short.contains("-"), short)
        XCTAssertTrue(full.label.contains(" · " + short), "\(full.label) has \(short)")
        let copy = app.buttons["about.copy"]
        copy.tap()
        let copied = NSPredicate(format: "label == %@", "Copied")
        expectation(for: copied, evaluatedWith: copy)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.buttons["about.labs"].exists)
        screenshot(app, "about")
        app.buttons["about.done"].tap()
        XCTAssertTrue(full.waitForNonExistence(timeout: 5))
    }

    /// The repo's local sample shoot (read-only), opened from the host.
    @MainActor
    func testSampleShootGrid() throws {
        let sample = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path]
        app.launch()
        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 30), "shoot never opened")
        let s = try snapshot(app)
        XCTAssertEqual(s.screen, "shoot")
        XCTAssertGreaterThanOrEqual(s.photoCount ?? 0, 60)
        XCTAssertTrue(stats.label.contains("\(s.photoCount ?? 0) photos"), stats.label)
        XCTAssertTrue(stats.label.contains("rejected"), stats.label)
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC04176"].waitForExistence(timeout: 5))
        screenshot(app, "grid-sample")
    }

    @MainActor
    func testViewerOpensSwipesZoomsAndReturns() throws {
        let sample = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC04176"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()

        let info = app.staticTexts["viewer.info"]
        XCTAssertTrue(info.waitForExistence(timeout: 10))
        XCTAssertTrue(info.label.hasPrefix("DSC04176 · HIF"), info.label)
        // Shutter · aperture · ISO, in the camera's format (no real values in the repo).
        let exposure = app.staticTexts["viewer.exposure"].label
        XCTAssertNotNil(exposure.range(of: #"^1/\d+ · f/[\d.]+ · ISO \d+$"#, options: .regularExpression), exposure)
        let position = app.descendants(matching: .any)["viewer.position"].label
        let image = app.descendants(matching: .any)["viewer.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        let opened = try snapshot(app)
        XCTAssertEqual(opened.viewerAFFrame, true, "the sample photo has a focus frame")
        XCTAssertGreaterThan(opened.viewerAFPoints ?? 0, 0, "and focal-plane AF points")
        screenshot(app, "viewer")

        image.swipeLeft()
        let moved = NSPredicate(format: "label != %@", position)
        expectation(for: moved, evaluatedWith: app.descendants(matching: .any)["viewer.position"])
        waitForExpectations(timeout: 5)
        let stem = try XCTUnwrap(try snapshot(app).viewerStem)
        XCTAssertNotEqual(stem, "DSC04176")

        app.descendants(matching: .any)["viewer.image"].doubleTap()
        let zoomed = NSPredicate(format: "label CONTAINS %@", "· 100%")
        expectation(for: zoomed, evaluatedWith: app.staticTexts["viewer.info"])
        waitForExpectations(timeout: 5)
        XCTAssertEqual(try snapshot(app).viewerZoomPercent, 100)
        screenshot(app, "viewer-100")

        app.buttons["viewer.close"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 5))
        XCTAssertEqual(try snapshot(app).lastViewed, stem.lowercased())
    }

    /// Scoring writes sidecars, so this uses the app's own synthetic folder.
    @MainActor
    func testScoringInTheViewer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:3"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00001"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()

        let star = app.descendants(matching: .any)["rating.star"]
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["score.pill"].label, "unrated")
        star.tap()
        // Next photo after rating.
        let moved = NSPredicate(format: "label BEGINSWITH %@", "DSC00002")
        expectation(for: moved, evaluatedWith: app.staticTexts["viewer.info"])
        waitForExpectations(timeout: 5)
        app.descendants(matching: .any)["rating.reject"].tap()
        let movedAgain = NSPredicate(format: "label BEGINSWITH %@", "DSC00003")
        expectation(for: movedAgain, evaluatedWith: app.staticTexts["viewer.info"])
        waitForExpectations(timeout: 5)
        app.descendants(matching: .any)["rating.label"].tap()
        let labelled = NSPredicate(format: "label CONTAINS %@", "Green")
        expectation(for: labelled, evaluatedWith: app.descendants(matching: .any)["score.pill"])
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.staticTexts["viewer.info"].label.hasPrefix("DSC00003"), "a label tap doesn't move on")
        screenshot(app, "viewer-scored")

        app.buttons["viewer.close"].tap()
        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 5))
        let saved = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "1 rated", "1 rejected")
        expectation(for: saved, evaluatedWith: stats)
        waitForExpectations(timeout: 5)
        for _ in 0 ..< 50 where (try snapshot(app).unsaved ?? 0) > 0 { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(try snapshot(app).unsaved, 0, "everything written")
        XCTAssertFalse(app.descendants(matching: .any)["banner.unsaved"].exists)

        // On the rejected photo, Reject is Unreject: back to unrated, and it
        // stays on that photo.
        app.descendants(matching: .any)["grid.tile.DSC00002"].tap()
        let reject = app.descendants(matching: .any)["rating.reject"]
        XCTAssertTrue(reject.waitForExistence(timeout: 10))
        XCTAssertEqual(reject.label, "Unreject")
        XCTAssertEqual(app.descendants(matching: .any)["score.pill"].label, "rejected")
        screenshot(app, "viewer-unreject")
        reject.tap()
        expectation(for: NSPredicate(format: "label == %@", "unrated"), evaluatedWith: app.descendants(matching: .any)["score.pill"])
        waitForExpectations(timeout: 5)
        XCTAssertEqual(reject.label, "Reject")
        XCTAssertTrue(app.staticTexts["viewer.info"].label.hasPrefix("DSC00002"), "Unreject doesn't move on")
        app.buttons["viewer.close"].tap()
        let unrejected = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "1 rated", "0 rejected")
        expectation(for: unrejected, evaluatedWith: stats)
        waitForExpectations(timeout: 5)
        for _ in 0 ..< 50 where (try snapshot(app).unsaved ?? 0) > 0 { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(try snapshot(app).unsaved, 0, "the unreject written too")
    }

    @MainActor
    func testDetailsPanelTogglesAndLeftHandedSetting() throws {
        let sample = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC04176"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "tile")
        tile.tap()
        let image = app.descendants(matching: .any)["viewer.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10), "viewer")
        XCTAssertTrue(app.descendants(matching: .any)["rating.blockedReason"].exists, "sample/ is read-only")
        XCTAssertFalse(app.buttons["viewer.settings"].exists, "Settings lives in the details panel")
        let fullHeight = image.frame.height

        // Opens docked at the bottom; the photo shrinks to fit above it.
        app.buttons["viewer.details"].tap()
        let panel = app.descendants(matching: .any)["details.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "panel")
        XCTAssertEqual(try snapshot(app).detailsOpen, true)
        XCTAssertTrue(app.descendants(matching: .any)["details.histogram"].exists, "histogram")
        XCTAssertTrue(app.descendants(matching: .any)["details.camera"].exists, "camera row")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertLessThan(image.frame.height, fullHeight - 50, "the photo makes room")
        XCTAssertLessThanOrEqual(image.frame.maxY, panel.frame.minY + 1, "the photo sits above the panel")
        screenshot(app, "details")

        // Quick toggles in the panel's top row change the viewer settings
        // (they persist on the simulator, so each is flipped back).
        let before = try snapshot(app)
        for (id, key) in [("details.afToggle", \Snapshot.showAFOverlay), ("details.exposureToggle", \Snapshot.showExposurePill)] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists, id)
            button.tap()
            XCTAssertEqual(try snapshot(app)[keyPath: key], !(before[keyPath: key] ?? true), "\(id) flips it")
            XCTAssertEqual(button.value as? String, (try snapshot(app)[keyPath: key] ?? false) ? "on" : "off")
            button.tap()
            XCTAssertEqual(try snapshot(app)[keyPath: key], before[keyPath: key], "\(id) back")
        }
        let exposureShown = app.staticTexts["viewer.exposure"].exists
        app.buttons["details.exposureToggle"].tap()
        XCTAssertNotEqual(app.staticTexts["viewer.exposure"].waitForExistence(timeout: 1), exposureShown, "the pill follows the toggle")
        app.buttons["details.exposureToggle"].tap()

        image.swipeLeft()
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "sticky across photos")
        // A swipe down on the panel itself closes it, as one on the photo does.
        let top = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 250)))
        let swipedClosed = app.descendants(matching: .any)["details.panel"].waitForNonExistence(timeout: 3)
        let drag = try snapshot(app).detailsDrag
        XCTAssertTrue(swipedClosed, "swiped closed (\(String(describing: drag)))")
        XCTAssertEqual(try snapshot(app).detailsOpen, false)
        XCTAssertTrue(image.exists, "closing the panel doesn't close the viewer")
        app.buttons["viewer.details"].tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        app.buttons["viewer.details"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["details.panel"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(try snapshot(app).detailsOpen, false)

        let star = app.descendants(matching: .any)["rating.star"]
        let width = app.windows.firstMatch.frame.width
        let toggle = app.switches["settings.leftHanded"]
        func openSettings() {
            if !app.buttons["viewer.settings"].exists { app.buttons["viewer.details"].tap() }
            XCTAssertTrue(app.buttons["viewer.settings"].waitForExistence(timeout: 5), "settings button")
            app.buttons["viewer.settings"].tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        }
        // Settings persist on the simulator: start from right-handed.
        openSettings()
        if (toggle.value as? String) == "1" { toggle.switches.firstMatch.tap() }
        app.buttons["Done"].tap()
        XCTAssertGreaterThan(star.frame.midX, width / 2, "right-handed")
        openSettings()
        toggle.switches.firstMatch.tap()
        app.buttons["Done"].tap()
        XCTAssertLessThan(app.descendants(matching: .any)["rating.star"].frame.midX, width / 2, "left-handed moves the buttons")
        screenshot(app, "left-handed")
        // Leave the setting as it was.
        openSettings()
        toggle.switches.firstMatch.tap()
        app.buttons["Done"].tap()
    }

    /// Picking a text size applies at once and keeps Settings and the photo
    /// open (System ↔ a size must not rebuild the screens under it).
    @MainActor
    func testTextSizeSettingKeepsTheScreen() throws {
        let app = XCUIApplication()
        // Launch-only "System", whatever an earlier run chose.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:3", "-textSize", ""]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00002"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        XCTAssertTrue(app.buttons["viewer.details"].waitForExistence(timeout: 10))
        app.buttons["viewer.details"].tap()
        let settingsButton = app.buttons["viewer.settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let picker = app.descendants(matching: .any)["settings.textSize"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let titleBefore = app.navigationBars["Settings"].frame.height
        let rowBefore = picker.frame.height
        picker.tap()
        let larger = app.buttons["Extra Extra Large"]
        XCTAssertTrue(larger.waitForExistence(timeout: 5), "the size list opens")
        larger.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(app.navigationBars["Settings"].exists, "Settings stays open")
        XCTAssertTrue(picker.label.contains("Extra Extra Large") || (picker.value as? String)?.contains("Extra Extra Large") == true,
                      "picked: \(picker.label) \(String(describing: picker.value))")
        screenshot(app, "settings-text-size")
        XCTAssertGreaterThan(picker.frame.height, rowBefore + 4, "the text got bigger")
        // Back to System, still in place.
        picker.tap()
        let system = app.buttons["System"]
        XCTAssertTrue(system.waitForExistence(timeout: 5))
        // A short screen opens the list at the current size: scroll up to System.
        let current = app.buttons["Extra Extra Large"]
        // (Frames: asking an off-screen item isHittable fails the test.)
        let window = app.windows.firstMatch.frame
        for _ in 0 ..< 4 where !window.contains(system.frame) && window.contains(current.frame) {
            let from = current.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 250)))
        }
        system.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(app.navigationBars["Settings"].exists, "Settings stays open")
        XCTAssertEqual(app.navigationBars["Settings"].frame.height, titleBefore, accuracy: 1)
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["viewer.info"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["viewer.info"].label.hasPrefix("DSC00002"), "same photo")
    }
}
