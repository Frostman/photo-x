import XCTest

/// Grid pinch (columns per screen and orientation, kept across launches,
/// shown and reset in Settings) and RAW in the viewer.
final class GridAndRawTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private struct Snapshot: Decodable {
        var gridPlace: String?
        var gridColumns: Int?
        var gridDefaultColumns: Int?
        var viewerShowsRAW: Bool?
        var viewerWantsRAW: Bool?
        var viewerZoomPercent: Int?
        var viewerStem: String?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        return try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element.value as? String).utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10,
                         _ check: (Snapshot) -> Bool) throws -> Snapshot {
        let end = Date().addingTimeInterval(timeout)
        var s = try snapshot(app)
        while !check(s), Date() < end {
            Thread.sleep(forTimeInterval: 0.1)
            s = try snapshot(app)
        }
        XCTAssertTrue(check(s), "\(what): \(s)")
        return s
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Tiles on screen, top to bottom, left to right.
    @MainActor
    private func visibleTiles(_ app: XCUIApplication) -> [String] {
        let scroll = app.descendants(matching: .any)["grid.scroll"].frame
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'"))
            .allElementsBoundByIndex
            .map { ($0.identifier, $0.frame) }
            .filter { scroll.intersects($0.1) && $0.1.midY > scroll.minY && $0.1.midY < scroll.maxY }
            .sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }
            .map(\.0)
    }

    @MainActor
    func testPinchChangesColumnsKeepsThePlaceAndRemembersIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:200", "-PhotoXResetGrid", "YES"]
        app.launch()
        let scroll = app.descendants(matching: .any)["grid.scroll"]
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 20))
        let start = try waitFor(app, "grid place known") { $0.gridPlace != nil }
        let defaultCount = try XCTUnwrap(start.gridDefaultColumns)
        XCTAssertEqual(start.gridColumns, defaultCount)

        // Into the shoot, then pinch out: bigger tiles, fewer columns, the
        // same photos still in view.
        scroll.swipeUp()
        scroll.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        let before = visibleTiles(app)
        // The grid keeps the photo at its top in view.
        let anchor = try XCTUnwrap(before.first, "a tile in view")
        screenshot(app, "grid-before-pinch")
        scroll.pinch(withScale: 2.0, velocity: 1.0)
        let pinched = try waitFor(app, "pinch out saves fewer columns") { ($0.gridColumns ?? 99) < defaultCount }
        Thread.sleep(forTimeInterval: 1)
        screenshot(app, "grid-pinched")
        XCTAssertTrue(visibleTiles(app).contains(anchor), "\(anchor) still in view after the pinch: \(visibleTiles(app)), before \(before)")

        // Kept across launches, for this screen and orientation.
        app.terminate()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:200"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 20))
        _ = try waitFor(app, "same columns after relaunch") { $0.gridColumns == pinched.gridColumns }

        // Settings shows it, the default, and resets it.
        app.buttons["grid.settings"].tap()
        let stepper = app.descendants(matching: .any)["settings.gridColumns"]
        XCTAssertTrue(stepper.waitForExistence(timeout: 5))
        XCTAssertEqual(stepper.value as? String, "\(pinched.gridColumns ?? 0)")
        XCTAssertTrue(app.descendants(matching: .any)["settings.gridDefault"].label.contains("\(defaultCount)"))
        screenshot(app, "grid-settings")
        let reset = app.buttons["settings.gridReset"]
        // Short drags: a fling can carry the button past the top of a long list.
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 12 where !(reset.exists && reset.isHittable) {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        }
        reset.tap()
        _ = try waitFor(app, "reset to default") { $0.gridColumns == defaultCount }
        XCTAssertFalse(app.buttons["settings.gridReset"].isEnabled)
    }

    /// Closing the viewer brings the grid back at the photo it showed
    /// last (the grid is built anew, at its top), outlined.
    @MainActor
    func testClosingTheViewerScrollsTheGridToTheLastPhoto() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:200"]
        app.launch()
        let scroll = app.descendants(matching: .any)["grid.scroll"]
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00001"].waitForExistence(timeout: 20))
        scroll.swipeUp()
        scroll.swipeUp()
        scroll.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        // (Not one whose middle is under a button of the Duo's column.)
        let id = try XCTUnwrap(visibleTiles(app).last { app.descendants(matching: .any)[$0].isHittable }, "a tile in view")
        let tile = app.descendants(matching: .any)[id]
        tile.tap()
        XCTAssertTrue(app.buttons["viewer.close"].waitForExistence(timeout: 10))
        app.buttons["viewer.close"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        screenshot(app, "grid-back-from-viewer")
        let visible = visibleTiles(app)
        XCTAssertTrue(visible.contains(id), "\(id) in view: \(visible)")
        XCTAssertFalse(visible.contains("grid.tile.DSC00001"), "not back at the top: \(visible)")
        XCTAssertEqual(tile.value as? String, "last viewed")
    }

    /// From the open Settings sheet to its Rating Buttons screen.
    @MainActor
    private func openRatingButtons(_ app: XCUIApplication, _ row: XCUIElement) {
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let form = app.collectionViews.firstMatch
        for _ in 0 ..< 8 where !(row.exists && row.isHittable) { form.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Rating Buttons"].waitForExistence(timeout: 5))
    }

    /// The rating buttons setting: which show, top to bottom.
    @MainActor
    func testRatingButtonsFollowTheSetting() throws {
        let app = XCUIApplication()
        // Launch-only value (argument domain): Reject above Star, no Label.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:3", "-ratingButtons", "reject,star"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00001"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let star = app.descendants(matching: .any)["rating.star"]
        let reject = app.descendants(matching: .any)["rating.reject"]
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        XCTAssertTrue(reject.exists)
        XCTAssertFalse(app.descendants(matching: .any)["rating.label"].exists, "Label hidden")
        XCTAssertLessThan(reject.frame.midY, star.frame.midY, "Reject on top")
        screenshot(app, "rating-buttons-reject-star")

        // In Settings: show Label again; it comes back at the bottom.
        app.buttons["viewer.details"].tap()
        let settings = app.descendants(matching: .any)["viewer.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let buttons = app.descendants(matching: .any)["settings.ratingButtons"]
        openRatingButtons(app, buttons)
        let labelToggle = app.switches["settings.ratingButtons.label"]
        XCTAssertTrue(labelToggle.waitForExistence(timeout: 5))
        XCTAssertEqual(labelToggle.value as? String, "0")
        labelToggle.switches.firstMatch.tap()
        let on = NSPredicate(format: "value == '1'")
        expectation(for: on, evaluatedWith: labelToggle)
        waitForExpectations(timeout: 5)
        screenshot(app, "rating-buttons-settings")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].tap()
        app.buttons["viewer.details"].tap()
        let label = app.descendants(matching: .any)["rating.label"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(label.frame.midY, star.frame.midY, "Label back at the bottom")

        // That change was saved: put the default back for the other tests.
        app.buttons["viewer.details"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        openRatingButtons(app, buttons)
        let reset = app.buttons["settings.ratingButtons.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: reset)
        waitForExpectations(timeout: 5)
    }

    /// Share asks HIF, RAW or both, then opens the system share sheet.
    @MainActor
    func testShareAsksWhichFileThenOpensTheShareSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:3"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00001"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let share = app.buttons["viewer.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()

        let both = app.buttons["HIF + RAW"]
        XCTAssertTrue(both.waitForExistence(timeout: 5), "the menu asks which file")
        XCTAssertTrue(app.buttons["HIF"].exists)
        XCTAssertTrue(app.buttons["RAW (ARW)"].exists)
        screenshot(app, "share-menu")
        both.tap()

        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the share sheet opens")
        Thread.sleep(forTimeInterval: 1)
        screenshot(app, "share-sheet")

        // Closing it gives the viewer back: Share works again.
        let close = app.buttons["Close"]
        if close.waitForExistence(timeout: 2) {
            close.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        }
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: sheet)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(share.isEnabled)
        share.tap()
        XCTAssertTrue(app.buttons["HIF"].waitForExistence(timeout: 5), "the menu again")
    }

    private var sample: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
    }

    @MainActor
    func testShowRAWButtonInDetails() throws {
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
        app.buttons["viewer.details"].tap()
        let button = app.buttons["details.rawToggle"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertEqual(button.label, "Show RAW")
        button.tap()
        _ = try waitFor(app, "RAW on screen", timeout: 30) { $0.viewerShowsRAW == true }
        XCTAssertTrue(info.label.hasPrefix("DSC04176 · RAW"), info.label)
        XCTAssertEqual(button.label, "Show HIF")
        screenshot(app, "viewer-raw")
        button.tap()
        _ = try waitFor(app, "back to the HIF") { $0.viewerShowsRAW == false && $0.viewerWantsRAW == false }
        XCTAssertTrue(info.label.hasPrefix("DSC04176 · HIF"), info.label)
    }

    @MainActor
    func testZoomingTo100SwitchesToRAWWhenOn() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path, "-switchToRAWAbove100", "YES"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC04176"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        let image = app.descendants(matching: .any)["viewer.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        _ = try waitFor(app, "fit") { ($0.viewerZoomPercent ?? 0) > 0 }
        XCTAssertEqual(try snapshot(app).viewerWantsRAW, false)
        image.doubleTap()
        _ = try waitFor(app, "100% switches to RAW", timeout: 60) { $0.viewerZoomPercent == 100 && $0.viewerShowsRAW == true }
        // Never back on its own: fit again keeps the RAW.
        image.doubleTap()
        _ = try waitFor(app, "fit again") { ($0.viewerZoomPercent ?? 100) < 100 }
        XCTAssertEqual(try snapshot(app).viewerWantsRAW, true)

        // The next photo opens as its HIF/JPG, and a double tap to 100%
        // switches it too (its fit level is the same as the last photo's).
        let before = try snapshot(app).viewerStem
        image.swipeLeft()
        _ = try waitFor(app, "next photo") { $0.viewerStem != before && $0.viewerWantsRAW == false && ($0.viewerZoomPercent ?? 0) > 0 }
        image.doubleTap()
        _ = try waitFor(app, "100% switches the next photo to RAW", timeout: 60) { $0.viewerZoomPercent == 100 && $0.viewerShowsRAW == true }
    }
}
