import XCTest

/// The save status (SS1, SS2): "Saving" shows in the viewer and the grid
/// while a score takes over a second to save, then clears, and nothing
/// else on screen moves when it shows (owner, 2026-12-26).
final class SaveStatusTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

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

    /// The element's value, or nil if it isn't there (the viewer's status
    /// is left out for VoiceOver while all is saved).
    @MainActor
    private func value(_ app: XCUIApplication, _ id: String) -> String? {
        let e = element(app, id)
        return e.exists ? e.value as? String : nil
    }

    @MainActor
    private func waitForValue(_ app: XCUIApplication, _ id: String, _ want: (String?) -> Bool, timeout: TimeInterval,
                              _ what: String) {
        let end = Date().addingTimeInterval(timeout)
        while !want(value(app, id)), Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(want(value(app, id)), "\(what): \(value(app, id) ?? "absent")")
    }

    private struct Snapshot: Decodable {
        var screen: String
        var closePrompt: String?
        var savesLeft: Int?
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

    /// Where each of `ids` is on screen.
    @MainActor
    private func frames(_ app: XCUIApplication, _ ids: [String]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, element(app, $0).frame) })
    }

    @MainActor
    func testSavingShowsAfterASecondAndNothingMoves() throws {
        let app = XCUIApplication()
        // Each save takes 3 s. The usual columns, whatever an earlier run
        // left: with few, coming back from the viewer scrolls.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:4", "-PhotoXSlowWrites", "3000", "-PhotoXResetGrid", "YES"]
        app.launch()

        // The grid: all saved, said quietly at the end of the stats line.
        let tile = element(app, "grid.tile.DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        waitForValue(app, "grid.saveStatus", { $0 == "saved" }, timeout: 5, "the grid says all saved")
        // The status's own frame covers only what it shows; its slot is
        // fixed (the stats line around it is checked).
        let gridIDs = ["shoot.stats", "grid.tile.DSC00001", "grid.tile.DSC00004"]
        let statusY = element(app, "grid.saveStatus").frame.midY
        let gridBefore = frames(app, gridIDs)
        tile.tap()

        // The viewer: nothing shows while all is saved.
        let star = element(app, "rating.star")
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        let viewerIDs = ["viewer.info", "rating.star", "rating.reject", "rating.label", "viewer.close"]
        let viewerBefore = frames(app, viewerIDs)
        let quiet = value(app, "viewer.saveStatus")
        XCTAssertTrue(quiet == nil || quiet == "saved", "nothing while all is saved: \(quiet ?? "absent")")

        star.tap()
        // Saving shows once the save has taken a second, and the rest stays put.
        waitForValue(app, "viewer.saveStatus", { $0 == "saving" }, timeout: 5, "the viewer says saving")
        screenshot(app, "viewer-saving")
        let viewerSaving = frames(app, viewerIDs)
        for id in viewerIDs {
            XCTAssertEqual(viewerSaving[id], viewerBefore[id], "\(id) didn't move")
        }
        // Then it's saved: the status clears (after showing for at least a second).
        waitForValue(app, "viewer.saveStatus", { $0 == nil || $0 == "saved" }, timeout: 10, "the viewer's status clears")
        XCTAssertFalse(element(app, "banner.unsaved").exists, "saving never shows the banner")
        for id in viewerIDs {
            XCTAssertEqual(element(app, id).frame, viewerBefore[id], "\(id) didn't move")
        }

        // Another score, then back to the grid while it saves.
        star.tap()
        app.buttons["viewer.close"].tap()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 5))
        waitForValue(app, "grid.saveStatus", { $0 == "saving" }, timeout: 5, "the grid says saving")
        screenshot(app, "grid-saving")
        XCTAssertEqual(element(app, "grid.saveStatus").frame.midY, statusY, accuracy: 0.5, "on the same line")
        for id in gridIDs {
            XCTAssertEqual(element(app, id).frame, gridBefore[id], "\(id) didn't move")
        }
        waitForValue(app, "grid.saveStatus", { $0 == "saved" }, timeout: 10, "the grid says all saved again")
        for id in gridIDs {
            XCTAssertEqual(element(app, id).frame, gridBefore[id], "\(id) didn't move")
        }
    }

    /// Close shoot while scores are still saving asks first, with the count
    /// (owner, 2026-12-26): Cancel keeps the shoot; Close When Saved closes
    /// it by itself once they're saved.
    @MainActor
    func testClosingWhileSavingAsksThenClosesWhenSaved() throws {
        let app = XCUIApplication()
        // Each save takes 9 s (under the 10 s after which a save counts as
        // not answering): four scores keep it saving for about 36 s. The
        // steps up to "when saved" take about 20 s, more on a busy Mac.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:5", "-PhotoXSlowWrites", "9000"]
        app.launch()
        for stem in ["DSC00001", "DSC00002", "DSC00003", "DSC00004"] {
            let tile = element(app, "grid.tile.\(stem)")
            XCTAssertTrue(tile.waitForExistence(timeout: 20))
            tile.tap()
            let star = element(app, "rating.star")
            XCTAssertTrue(star.waitForExistence(timeout: 10))
            star.tap()
            app.buttons["viewer.close"].tap()
        }
        let close = element(app, "shoot.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        waitForValue(app, "grid.saveStatus", { $0 == "saving" }, timeout: 5, "the grid says saving")

        // Asks, with how many are left, over the grid (which doesn't move);
        // Cancel keeps the shoot open.
        let gridIDs = ["shoot.stats", "grid.tile.DSC00001", "grid.tile.DSC00005"]
        let gridBefore = frames(app, gridIDs)
        close.tap()
        let card = element(app, "closePrompt.card")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Close asks while saving")
        let asking = try waitFor(app, "the prompt asks") { $0.closePrompt == "asking" }
        XCTAssertGreaterThan(asking.savesLeft ?? 0, 0)
        XCTAssertTrue(element(app, "closePrompt.title").label.contains("still saving"), element(app, "closePrompt.title").label)
        XCTAssertTrue(element(app, "closePrompt.whenSaved").exists)
        XCTAssertTrue(element(app, "closePrompt.now").exists)
        screenshot(app, "close-asking")
        for id in gridIDs {
            XCTAssertEqual(element(app, id).frame, gridBefore[id], "\(id) didn't move")
        }
        element(app, "closePrompt.cancel").tap()
        _ = try waitFor(app, "Cancel keeps the shoot") { $0.closePrompt == nil && $0.screen == "shoot" }
        XCTAssertFalse(card.exists)

        // Close When Saved: it counts down, then closes by itself.
        close.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5), "asks again while saving")
        let buttonIDs = ["closePrompt.now", "closePrompt.cancel"]
        let buttonsBefore = frames(app, buttonIDs)
        element(app, "closePrompt.whenSaved").tap()
        let whenSaved = try waitFor(app, "waits to close") { $0.closePrompt == "whenSaved" }
        XCTAssertEqual(whenSaved.screen, "shoot")
        XCTAssertTrue(element(app, "closePrompt.title").label.contains("Closing when saved"), element(app, "closePrompt.title").label)
        for id in buttonIDs {
            XCTAssertEqual(element(app, id).frame, buttonsBefore[id], "\(id) stays where it was")
        }
        screenshot(app, "close-when-saved")
        let closed = try waitFor(app, "closes once saved", timeout: 40) { $0.screen == "start" }
        XCTAssertNil(closed.closePrompt)
        XCTAssertTrue(element(app, "start.openFolder").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "banner.unsavedElsewhere").exists, "everything was saved")
    }
}
