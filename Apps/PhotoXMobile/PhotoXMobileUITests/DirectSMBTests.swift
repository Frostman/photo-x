import XCTest

/// Labs → Direct SMB: the screen opens from Labs with its form. When a
/// throwaway test server on this Mac is named (TEST_RUNNER_PHOTOX_SMB_TEST,
/// `127.0.0.1:port:share:user:password`, with a `shoot` folder), it also
/// connects and lists the folder. Reads only.
final class DirectSMBTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var smbStatus: String
        var smbPhotos: Int?
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        let field = element(app, id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "\(id) missing")
        // At the right end (the fields are right-aligned): the cursor goes
        // after what's there, so deleting clears it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if let old = field.value as? String, !old.isEmpty, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        }
        field.typeText(text)
        if id != "smb.password" { XCTAssertEqual(field.value as? String, text, "\(id) typed") }
        // Return closes the keyboard, so the next field isn't under it (the
        // Duo's landscape screen is short).
        field.typeText("\n")
    }

    /// The Files pickers: tapping "Photo folder in Files" shows the folder
    /// picker, and the folder chosen there (its own Open: the folder it
    /// starts in) shows in the row.
    @MainActor
    func testFilesPickerSetsTheFolder() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        let link = element(app, "labs.directSMB")
        XCTAssertTrue(link.waitForExistence(timeout: 5), "Direct SMB in Labs")
        link.tap()
        let row = element(app, "smb.pick.folder")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the Files row")
        XCTAssertTrue(row.label.contains("Choose"), "nothing picked yet: \(row.label)")
        row.tap()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10), "the folder picker shows")
        // It starts in Recents, where Open is off: go to On My iPhone/iPad.
        let browse = app.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 3), browse.isHittable { browse.tap() }
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My'")).firstMatch
        XCTAssertTrue(local.waitForExistence(timeout: 10), "On My iPhone/iPad in the picker")
        local.tap()
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: open)
        waitForExpectations(timeout: 10)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "direct-smb-picker"
        shot.lifetime = .keepAlways
        add(shot)
        // A tap while the picker is still moving into the folder can be
        // lost (the picker stays): let it settle, and tap again if needed.
        sleep(1)
        open.tap()
        let picker = app.descendants(matching: .any)["Browse View (Picker)"]
        if !picker.waitForNonExistence(timeout: 10), open.isHittable { open.tap() }
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        let picked = NSPredicate(format: "NOT (label CONTAINS 'Choose')")
        expectation(for: picked, evaluatedWith: row)
        waitForExpectations(timeout: 30)
    }

    @MainActor
    func testDirectSMBOpensFromLabsAndConnects() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        let link = element(app, "labs.directSMB")
        XCTAssertTrue(link.waitForExistence(timeout: 5), "Direct SMB in Labs")
        link.tap()
        XCTAssertTrue(element(app, "smb.host").waitForExistence(timeout: 5), "the form")
        XCTAssertTrue(element(app, "smb.connect").exists)
        XCTAssertFalse(element(app, "smb.connect").isEnabled, "nothing to connect to yet")
        XCTAssertEqual(try snapshot(app).smbStatus, "idle")

        guard let spec = ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST"] else { return }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, parts[0] == "127.0.0.1" else { return XCTFail("PHOTOX_SMB_TEST must name 127.0.0.1") }
        type(app, "smb.host", parts[0])
        type(app, "smb.port", parts[1])
        type(app, "smb.share", parts[2])
        type(app, "smb.user", parts[3])
        type(app, "smb.password", parts[4])
        type(app, "smb.folder", "shoot")
        element(app, "smb.connect").tap()
        let deadline = Date().addingTimeInterval(20)
        var s = try snapshot(app)
        while s.smbStatus == "connecting" || s.smbStatus == "idle", Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            s = try snapshot(app)
        }
        XCTAssertEqual(s.smbStatus, "connected")
        XCTAssertGreaterThan(s.smbPhotos ?? 0, 0)
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Connected · SMB'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), "the screen says it's connected")
        // The test server (SMB 2.02) can't encrypt: the screen says so.
        let encryption = app.descendants(matching: .any)["smb.encryption"].firstMatch
        XCTAssertTrue(encryption.waitForExistence(timeout: 5), "the encryption row is shown")
        XCTAssertTrue(encryption.label.contains("Off"), "encryption reads Off, got \(encryption.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "direct-smb-connected"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
