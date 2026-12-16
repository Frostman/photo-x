import XCTest

/// Bursts in the grid and the viewer, on a fixture whose photos come in
/// bursts (repeating: single, 4, single, 3 and 2 back to back, single).
final class BurstTests: XCTestCase {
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
    func testTheGridMarksBursts() throws {
        let app = launch()
        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 20), "shoot never opened")
        XCTAssertFalse(stats.label.contains("burst"), "the summary doesn't count bursts: \(stats.label)")
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00002"].label.contains("burst frame 1 of 4"))
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00010"].label.contains("burst frame 1 of 2"),
                      "the second of two bursts in a row starts its own count")
        XCTAssertFalse(app.descendants(matching: .any)["grid.tile.DSC00001"].label.contains("burst"))
        shot(app, "bursts-grid")
    }

    @MainActor
    func testTheViewerShowsTheBurstPositionAndCommandArrowsJump() throws {
        let app = launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00003"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let position = app.descendants(matching: .any)["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        XCTAssertTrue(position.label.contains("burst frame 2 of 4"), position.label)
        shot(app, "bursts-viewer")
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        // ⌘→: the next burst's first frame (DSC00007). The viewer takes the
        // keyboard a moment after it opens: press again until it answers.
        let info = app.descendants(matching: .any)["viewer.info"]
        XCTAssertTrue(press(app, .rightArrow, until: "DSC00007", info), info.label)
        XCTAssertTrue(press(app, .leftArrow, until: "DSC00002", info), info.label)
    }

    @MainActor
    private func press(_ app: XCUIApplication, _ key: XCUIKeyboardKey, until stem: String, _ info: XCUIElement) -> Bool {
        for _ in 0 ..< 3 {
            app.typeKey(key, modifierFlags: .command)
            let seen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", stem), object: info)
            if XCTWaiter.wait(for: [seen], timeout: 3) == .completed { return true }
        }
        return false
    }

    /// G (iPad keyboard) or holding Reject (touch) on DSC00002: the burst's
    /// other 3 frames are rejected, a note says so, and the viewer goes on
    /// to the next burst (DSC00007).
    @MainActor
    func testRejectingTheRestOfABurstMovesOn() throws {
        let app = launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00002"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        XCTAssertTrue(app.descendants(matching: .any)["viewer.position"].waitForExistence(timeout: 10))
        if UIDevice.current.userInterfaceIdiom == .pad {
            app.typeKey("g", modifierFlags: [])
        } else {
            let reject = app.descendants(matching: .any)["rating.reject"]
            XCTAssertTrue(reject.waitForExistence(timeout: 5))
            reject.press(forDuration: 1.0)
            let item = app.buttons["Reject 3 other frames"]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "the hold list says what it will do")
            shot(app, "bursts-reject-list")
            item.tap()
        }
        let note = app.descendants(matching: .any)["viewer.rejectedNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.label, "3 frames rejected")
        let info = app.descendants(matching: .any)["viewer.info"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'DSC00007'"), object: info)], timeout: 5),
                       .completed, info.label)
        // Back in the grid the other three show as rejected.
        app.descendants(matching: .any)["viewer.close"].tap()
        let third = app.descendants(matching: .any)["grid.tile.DSC00004"]
        XCTAssertTrue(third.waitForExistence(timeout: 10))
        XCTAssertTrue(third.label.contains("rejected"), third.label)
        XCTAssertFalse(app.descendants(matching: .any)["grid.tile.DSC00002"].label.contains("rejected"))
    }

    /// The stack button collapses each burst to one tile (its best-rated
    /// frame, else the first); tapping its bar opens just that burst.
    @MainActor
    func testCollapsingBurstsShowsOneTileEach() throws {
        let app = launch()
        let button = app.descendants(matching: .any)["grid.bursts"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        // (An item in the Duo's column has no value: the tiles below say it.)
        let ownButton = app.barColumn == nil
        if ownButton { XCTAssertEqual(button.value as? String, "expanded") }
        button.tap()
        if ownButton { XCTAssertEqual(button.value as? String, "collapsed") }
        let first = app.descendants(matching: .any)["grid.tile.DSC00002"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("burst of 4, collapsed"), first.label)
        XCTAssertFalse(app.descendants(matching: .any)["grid.tile.DSC00003"].exists, "the burst's other frames are folded away")
        // Each burst's other frames are folded away; its first and the
        // single shots stay (the grid builds only the rows on screen, so
        // check by name, not by count).
        for gone in ["DSC00004", "DSC00005", "DSC00008", "DSC00009", "DSC00011"] {
            XCTAssertFalse(app.descendants(matching: .any)["grid.tile.\(gone)"].exists, gone)
        }
        for shown in ["DSC00001", "DSC00006", "DSC00007", "DSC00010"] {
            XCTAssertTrue(app.descendants(matching: .any)["grid.tile.\(shown)"].exists, shown)
        }
        // The stats still count every frame.
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].label.contains("24 photos"))

        // Its bar opens just that burst.
        app.descendants(matching: .any)["grid.burstBar.DSC00002"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00003"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["grid.tile.DSC00008"].exists, "the next burst stays collapsed")

        // The viewer still goes through every frame.
        app.descendants(matching: .any)["grid.tile.DSC00007"].tap()
        let position = app.descendants(matching: .any)["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        XCTAssertTrue(position.label.hasPrefix("7 / 24"), position.label)
    }

    /// The sample shoot (read-only, when present): its 13 bursts, marked
    /// over real photos.
    @MainActor
    func testTheSampleShootsBursts() throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path]
        app.launch()
        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 60), "shoot never opened")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'burst frame 1 of'")).firstMatch
            .waitForExistence(timeout: 10), "the sample's bursts are marked")
        // Let the thumbnails come in before the picture.
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "thumbnails")], timeout: 3)
        shot(app, "bursts-sample")
    }
}
