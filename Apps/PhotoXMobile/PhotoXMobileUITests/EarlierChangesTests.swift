import XCTest

/// Unsaved changes from an earlier session that are never written by
/// themselves (their photo is gone, or can't be matched for certain): the
/// unsaved-scores list shows each with its score, and "Discard them all"
/// asks first. Checks the model (test snapshot) and the visible list.
final class EarlierChangesTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var unsaved: Int?
        var earlierElsewhere: Int?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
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
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Two changes for photos not in the folder and one that can't be
    /// matched: each list's "Discard them all" discards nothing until it's
    /// confirmed, then only that list.
    @MainActor
    func testDiscardThemAllAsksFirst() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:4", "-PhotoXUnsavedList", "YES",
                               "-PhotoXEarlierChanges", "YES"]
        app.launch()
        _ = try waitFor(app, "three earlier changes listed", timeout: 20) { $0.unsaved == 3 }
        for name in ["DSC09001", "DSC09002", "DSC00001"] {
            XCTAssertTrue(element(app, "unsaved.earlier.\(name)").waitForExistence(timeout: 5), "\(name) listed")
        }
        screenshot(app, "earlier-changes")

        // Gone from the folder: asks first, with the count.
        let stray = element(app, "unsaved.earlier.discardAll.stray")
        XCTAssertTrue(stray.waitForExistence(timeout: 5))
        stray.tap()
        let confirm = element(app, "unsaved.earlier.discardAll.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "asks before discarding")
        XCTAssertTrue(app.staticTexts["Discard 2 unsaved scores?"].exists, "says how many")
        screenshot(app, "earlier-changes-confirm")
        XCTAssertEqual(try snapshot(app).unsaved, 3, "nothing discarded before it's confirmed")
        confirm.tap()
        _ = try waitFor(app, "the two discarded") { $0.unsaved == 1 }
        XCTAssertFalse(element(app, "unsaved.earlier.DSC09001").exists)
        XCTAssertFalse(element(app, "unsaved.earlier.DSC09002").exists)
        XCTAssertTrue(element(app, "unsaved.earlier.DSC00001").exists, "the other list's change stays")

        // Can't be matched for certain: never applied, only discarded.
        XCTAssertFalse(element(app, "unsaved.earlier.apply.DSC00001").exists, "no Apply")
        let unidentified = element(app, "unsaved.earlier.discardAll.unidentified")
        XCTAssertTrue(unidentified.waitForExistence(timeout: 5))
        unidentified.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Discard 1 unsaved score?"].exists)
        XCTAssertEqual(try snapshot(app).unsaved, 1)
        confirm.tap()
        _ = try waitFor(app, "all discarded") { $0.unsaved == 0 }
        XCTAssertFalse(element(app, "unsaved.earlier.DSC00001").exists)
    }

    /// An interrupted save with no sidecar beside it (the sidecar's only
    /// copy): the list says so and offers Restore, no Apply; Discard asks
    /// first. Restore saves the 5★ over the restored sidecar.
    @MainActor
    func testTheOnlyCopyIsRestoredNotApplied() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:4", "-PhotoXUnsavedList", "YES",
                               "-PhotoXOnlyCopy", "YES"]
        app.launch()
        _ = try waitFor(app, "the 5★ waits on the leftover", timeout: 20) { $0.unsaved == 1 }
        // By label: the row's identifier covers its buttons.
        let restore = app.buttons["Restore it"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5), "Restore offered")
        XCTAssertTrue(app.staticTexts["DSC00001: its sidecar is missing"].exists, "says the sidecar is missing")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Apply'")).firstMatch.exists, "no Apply")
        screenshot(app, "only-copy")

        // Discard asks first, saying it's the only copy; Cancel keeps it.
        app.buttons["Discard it…"].firstMatch.tap()
        XCTAssertTrue(element(app, "unsaved.discardOnlyCopy.confirm").waitForExistence(timeout: 5), "asks first")
        XCTAssertTrue(app.staticTexts["Discard the only copy of DSC00001’s sidecar?"].exists)
        screenshot(app, "only-copy-confirm")
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.isHittable {
            cancel.tap()
        } else {
            // iPad and the Duo: a popover without Cancel; a tap just
            // beside it closes it.
            app.sheets.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: -0.15, dy: 0.5)).tap()
        }
        XCTAssertTrue(element(app, "unsaved.discardOnlyCopy.confirm").waitForNonExistence(timeout: 5), "the question closes")
        XCTAssertEqual(try snapshot(app).unsaved, 1, "nothing discarded")

        restore.tap()
        _ = try waitFor(app, "restored, then the 5★ saved") { $0.unsaved == 0 }
        XCTAssertFalse(app.buttons["Restore it"].exists)
    }

    /// Changes an earlier session left for a folder no window opens: the
    /// start screen says so in red, lists them, and "Discard them all" asks
    /// first, then removes them.
    @MainActor
    func testEarlierScoresElsewhereAreListedOnTheStartScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXEarlierElsewhere", "YES"]
        app.launch()
        _ = try waitFor(app, "two earlier changes listed", timeout: 20) { $0.earlierElsewhere == 2 }
        let banner = element(app, "banner.unsavedElsewhere")
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 scores in PhotoXEarlier-elsewhere from earlier aren’t saved yet. Open the folder to save them, or discard them."].exists)
        screenshot(app, "earlier-elsewhere")
        element(app, "banner.unsavedElsewhere.earlier").tap()
        for name in ["DSC07001", "DSC07002"] {
            XCTAssertTrue(element(app, "earlierElsewhere.\(name)").waitForExistence(timeout: 5), "\(name) listed")
        }
        let all = element(app, "earlierElsewhere.discardAll")
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let confirm = element(app, "earlierElsewhere.discardAll.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "asks before discarding")
        XCTAssertTrue(app.staticTexts["Discard 2 unsaved scores?"].exists, "says how many")
        screenshot(app, "earlier-elsewhere-confirm")
        XCTAssertEqual(try snapshot(app).earlierElsewhere, 2, "nothing discarded before it's confirmed")
        confirm.tap()
        _ = try waitFor(app, "both discarded") { $0.earlierElsewhere == 0 }
        XCTAssertFalse(banner.waitForExistence(timeout: 2), "the banner's gone")
    }
}
