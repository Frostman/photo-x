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

    /// Where each of `ids` is on screen.
    @MainActor
    private func frames(_ app: XCUIApplication, _ ids: [String]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, element(app, $0).frame) })
    }

    @MainActor
    func testSavingShowsAfterASecondAndNothingMoves() throws {
        let app = XCUIApplication()
        // Each save takes 3 s.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:4", "-PhotoXSlowWrites", "3000"]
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
}
