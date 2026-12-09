import XCTest

/// The viewer's keys, typed as from a hardware keyboard. Checks the model
/// (test snapshot) and the visible pills. Held-key repeat, other layouts,
/// Home/End and Esc (the simulator doesn't send them) and the menu bar can't be
/// typed here: `KeyMapTests` covers the mapping, the device checklist the
/// rest.
final class KeyboardTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var rated: Int?
        var rejected: Int?
        var viewerStem: String?
        var viewerZoomPercent: Int?
        var showAFOverlay: Bool?
        var detailsOpen: Bool?
        var unsaved: Int?
        var lastPress: String?
        var keyRuns: String?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 5,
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
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testViewerKeys() throws {
        // The Duo simulator gets no typed keys (its screenshots are black
        // too); keyboards are an iPad feature, also checked on the 17 Pro Max.
        try XCTSkipIf(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true,
                      "typed keys don't reach the app on the Duo simulator")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00001"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        XCTAssertTrue(app.descendants(matching: .any)["rating.star"].waitForExistence(timeout: 10))
        let pill = app.descendants(matching: .any)["score.pill"]

        // 3 sets three stars and moves on, once (not twice: a menu item and
        // the key responder both seeing it would skip a photo).
        app.typeKey("3", modifierFlags: [])
        var s = try waitFor(app, "3 rates and moves on") { $0.viewerStem == "DSC00002" && $0.rated == 1 }
        Thread.sleep(forTimeInterval: 0.5)
        s = try snapshot(app)
        XCTAssertEqual(s.viewerStem, "DSC00002", "one press acted once")
        XCTAssertEqual(s.keyRuns, "command 1 press 0 fallback 0", "3 went through its key command")

        // Arrows move without scoring.
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        _ = try waitFor(app, "→") { $0.viewerStem == "DSC00003" }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "←") { $0.viewerStem == "DSC00002" }
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: .option)
        _ = try waitFor(app, "⌥→ jumps 10") { $0.viewerStem == "DSC00012" }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: .option)
        _ = try waitFor(app, "⌥← jumps back 10") { $0.viewerStem == "DSC00002" }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "← to the first") { $0.viewerStem == "DSC00001" }
        XCTAssertTrue(pill.label.contains("3"), "DSC00001 kept its stars: \(pill.label)")

        // ] goes to the next unrated photo (DSC00002), R rejects it and moves on.
        app.typeKey("]", modifierFlags: [])
        _ = try waitFor(app, "] next unrated") { $0.viewerStem == "DSC00002" }
        app.typeKey("r", modifierFlags: [])
        _ = try waitFor(app, "R rejects") { $0.viewerStem == "DSC00003" && $0.rejected == 1 }

        // ⇧2 labels without moving; 0 on an unrated photo still moves on.
        app.typeKey("2", modifierFlags: .shift)
        let labelled = NSPredicate(format: "label CONTAINS %@", "Yellow")
        expectation(for: labelled, evaluatedWith: pill)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(try snapshot(app).viewerStem, "DSC00003", "a label doesn't move on")
        app.typeKey("0", modifierFlags: [])
        _ = try waitFor(app, "0 on an unrated photo changes nothing and moves on") {
            $0.viewerStem == "DSC00004" && $0.rated == 1 && $0.rejected == 1
        }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "← back") { $0.viewerStem == "DSC00003" }

        // I and A flip the details panel and the AF overlay.
        let before = try snapshot(app)
        app.typeKey("i", modifierFlags: [])
        _ = try waitFor(app, "I opens details") { $0.detailsOpen == true }
        XCTAssertTrue(app.descendants(matching: .any)["details.panel"].waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: [])
        _ = try waitFor(app, "A flips the AF overlay") { $0.showAFOverlay == !(before.showAFOverlay ?? true) }
        app.typeKey("i", modifierFlags: [])
        _ = try waitFor(app, "I closes details") { $0.detailsOpen == false }
        app.typeKey("a", modifierFlags: [])
        _ = try waitFor(app, "A again") { $0.showAFOverlay == before.showAFOverlay }

        // ? shows the shortcuts; keys don't reach the photo behind it.
        app.typeKey("/", modifierFlags: .shift)
        XCTAssertTrue(app.descendants(matching: .any)["help.rate3"].waitForExistence(timeout: 5), "? opens the help")
        screenshot(app, "keyboard-help")
        app.typeKey("5", modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.5)
        s = try snapshot(app)
        XCTAssertEqual(s.viewerStem, "DSC00003")
        XCTAssertEqual(s.rated, 1, "nothing rated behind the sheet")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["help.rate3"].waitForNonExistence(timeout: 5))

        // Keys work again after the sheet: 5 rates and moves on.
        Thread.sleep(forTimeInterval: 0.5)
        app.typeKey("5", modifierFlags: [])
        _ = try waitFor(app, "keys back after the sheet") { $0.viewerStem == "DSC00004" && $0.rated == 2 }

        // A repeated key never clears: 5 on a 5★ photo keeps it and moves on.
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "← to the 5★ photo") { $0.viewerStem == "DSC00003" }
        app.typeKey("5", modifierFlags: [])
        _ = try waitFor(app, "5 again keeps it") { $0.viewerStem == "DSC00004" && $0.rated == 2 }
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "←") { $0.viewerStem == "DSC00003" }
        XCTAssertTrue(pill.label.contains("5"), "still 5 stars: \(pill.label)")
        // R on a rejected photo keeps it rejected.
        app.typeKey(XCUIKeyboardKey.leftArrow, modifierFlags: [])
        _ = try waitFor(app, "← to the rejected photo") { $0.viewerStem == "DSC00002" }
        app.typeKey("r", modifierFlags: [])
        _ = try waitFor(app, "R again keeps it rejected") { $0.viewerStem == "DSC00003" && $0.rejected == 1 }

        // J: go to photo 10.
        app.typeKey("j", modifierFlags: [])
        let alert = app.alerts["Go to photo"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "J asks for a photo number")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("10")
        screenshot(app, "keyboard-jump")
        alert.buttons["Go"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        _ = try waitFor(app, "J goes to photo 10") { $0.viewerStem == "DSC00010" }
        XCTAssertEqual(try snapshot(app).rated, 2, "the digits typed into the alert scored nothing")

        // Keys work again after the alert.
        Thread.sleep(forTimeInterval: 0.5)
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        _ = try waitFor(app, "→ after the alert") { $0.viewerStem == "DSC00011" }

        // The value list stays open (the viewer doesn't take the keyboard
        // back from under it), and keys work after it closes unused.
        app.descendants(matching: .any)["rating.star"].press(forDuration: 1.0)
        let five = app.buttons["★★★★★"]
        XCTAssertTrue(five.waitForExistence(timeout: 5), "value list opens")
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertTrue(five.exists, "value list still open")
        // A key while the list is open doesn't score or move the photo
        // under it.
        app.typeKey("3", modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.5)
        let underList = try snapshot(app)
        XCTAssertEqual(underList.viewerStem, "DSC00011", "nothing moved under the value list")
        XCTAssertEqual(underList.rated, 2, "nothing scored under the value list")
        app.descendants(matching: .any)["viewer.position"].tap()
        XCTAssertTrue(five.waitForNonExistence(timeout: 5), "value list closed")
        Thread.sleep(forTimeInterval: 0.5)
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        _ = try waitFor(app, "→ after the value list") { $0.viewerStem == "DSC00012" }

        // Back to the grid (Esc too, but the simulator doesn't send it);
        // everything written.
        app.buttons["viewer.close"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 5))
        _ = try waitFor(app, "written") { $0.unsaved == 0 }
    }

    /// Space toggles Fit ↔ 100% (the sample shoot: synthetic photos don't decode).
    @MainActor
    func testSpaceTogglesZoom() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true,
                      "typed keys don't reach the app on the Duo simulator")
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
        XCTAssertTrue(app.descendants(matching: .any)["viewer.image"].waitForExistence(timeout: 10))
        let fit = try waitFor(app, "fit") { ($0.viewerZoomPercent ?? 0) > 0 }.viewerZoomPercent ?? 0
        XCTAssertLessThan(fit, 100)
        app.typeKey(" ", modifierFlags: [])
        _ = try waitFor(app, "Space zooms to 100%") { $0.viewerZoomPercent == 100 }
        app.typeKey(" ", modifierFlags: [])
        _ = try waitFor(app, "Space fits again") { $0.viewerZoomPercent == fit }
        // Reading this shoot never writes: R on a read-only folder does nothing.
        app.typeKey("r", modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.5)
        let s = try snapshot(app)
        XCTAssertEqual(s.viewerStem, "DSC04176", "a blocked photo's keys are quiet")
        XCTAssertFalse(app.alerts.firstMatch.exists, "and raise no alert")
    }
}
