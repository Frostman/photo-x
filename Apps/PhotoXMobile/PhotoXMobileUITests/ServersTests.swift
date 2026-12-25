import XCTest

/// Start → Servers against a throwaway test server on this Mac
/// (TEST_RUNNER_PHOTOX_SMB_TEST, `127.0.0.1:port:share:user:password`, with
/// a `shoot` folder of 6 photos and a `scratch` one). Nothing is rated;
/// New Folder makes uniquely named empty folders in `scratch`.
final class ServersTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var photoCount: Int?
        var servers: Int
        var serverOutcome: String?
        var serverEncrypted: Bool?
        var shootOnServer: Bool
        var serverSpeedSamples: Int?
        var serverPlan: String?
        var serverName: String?
        var serverRemembers: Bool?
        var serverID: String?
        var serverSignInNeeded: Bool?
    }

    private struct Target {
        var host: String
        var port: String
        var share: String
        var user: String
        var password: String
    }

    /// The test server, or a skip; a failure instead when the run started
    /// one (`just mobile-ui`: PHOTOX_SMB_TEST_REQUIRED).
    private func target() throws -> Target {
        let env = ProcessInfo.processInfo.environment
        struct Missing: Error, CustomStringConvertible { let description: String }
        func missing(_ why: String) -> Error {
            env["PHOTOX_SMB_TEST_REQUIRED"] == "1" ? Missing(description: why) : XCTSkip(why)
        }
        guard let spec = env["PHOTOX_SMB_TEST"] else { throw missing("no test server named") }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, parts[0] == "127.0.0.1" else { throw missing("PHOTOX_SMB_TEST must name 127.0.0.1") }
        return Target(host: parts[0], port: parts[1], share: parts[2], user: parts[3], password: parts[4])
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
    private func waitFor(_ app: XCUIApplication, seconds: Double = 30, _ done: (Snapshot) -> Bool) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(seconds)
        var s = try snapshot(app)
        while !done(s), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            s = try snapshot(app)
        }
        return s
    }

    /// Taps Connect and checks the form took it: busy (Connect off), or
    /// `reacted`. Under a full run's load the iPads have dropped that tap
    /// with the keyboard up (the form filled, no "Connecting…", no reply),
    /// so it's tapped once more then; a second miss fails where it waits.
    @MainActor
    private func tapConnect(_ app: XCUIApplication, reacted: () -> Bool) {
        let connect = element(app, "servers.form.connect")
        connect.tap()
        let deadline = Date().addingTimeInterval(5)
        while !(reacted() || (connect.exists && !connect.isEnabled)), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        if !reacted(), connect.exists, connect.isEnabled { connect.tap() }
    }

    @MainActor
    private func launch(server t: Target?, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"] + extra
        if let t { app.launchArguments += ["-PhotoXServer", "\(t.host):\(t.port):\(t.user):\(t.password)"] }
        app.launch()
        XCTAssertTrue(element(app, "start.servers").waitForExistence(timeout: 10), "Servers on the start screen")
        return app
    }

    /// Goes from the server's shares to the test share's `shoot` folder.
    @MainActor
    private func browseToShoot(_ app: XCUIApplication, _ t: Target) {
        let share = element(app, "servers.share.0")
        XCTAssertTrue(share.waitForExistence(timeout: 20), "the server's shares")
        XCTAssertTrue(share.label.lowercased().contains(t.share.lowercased()), "the test share: \(share.label)")
        share.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'servers.folder.'"))
        let shoot = rows.matching(NSPredicate(format: "label CONTAINS 'shoot'")).firstMatch
        XCTAssertTrue(shoot.waitForExistence(timeout: 20), "the share's folders")
        expectation(for: NSPredicate(format: "label CONTAINS '6 photos'"), evaluatedWith: shoot)
        waitForExpectations(timeout: 20)
        shoot.tap()
    }

    /// A saved server: tap it, browse to a folder with photos, see its
    /// lock, Open it: the shoot is on the server, and the server's row
    /// then shows its last connection with the lock ("Not encrypted": the
    /// test server has no encryption).
    @MainActor
    func testASavedServerOpensAFolderAndShowsItsLock() throws {
        let t = try target()
        let app = launch(server: t)
        var s = try snapshot(app)
        XCTAssertEqual(s.servers, 1)
        XCTAssertNil(s.serverEncrypted, "nothing known before the first connection")
        element(app, "start.servers").tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        XCTAssertTrue(row.label.contains("Test server"), row.label)
        XCTAssertFalse(row.label.contains("ncrypted"), "no lock before the first connection: \(row.label)")
        row.tap()
        browseToShoot(app, t)
        let photos = element(app, "servers.browse.photos")
        XCTAssertTrue(photos.waitForExistence(timeout: 20), "the folder's photos row")
        XCTAssertEqual(photos.label, "6 photos")
        let lock = element(app, "servers.browse.lock")
        XCTAssertTrue(lock.waitForExistence(timeout: 15), "the share's lock")
        XCTAssertTrue(lock.label.contains("Not encrypted"), "the share's lock: \(lock.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "servers-folder"
        shot.lifetime = .keepAlways
        add(shot)
        let open = element(app, "servers.open")
        XCTAssertTrue(open.waitForExistence(timeout: 5), "Open “shoot”")
        open.tap()

        s = try waitFor(app) { $0.screen == "shoot" }
        XCTAssertEqual(s.screen, "shoot")
        XCTAssertTrue(s.shootOnServer)
        XCTAssertEqual(s.photoCount, 6)
        XCTAssertEqual(s.serverOutcome, "connected")
        XCTAssertEqual(s.serverEncrypted, false)
    }

    /// The server's page after its first connection: the protocol, its
    /// lock in words, and the server ID it gave, pinned (the test server's
    /// is "AAAA…" in bytes, so its page also says what it reads as).
    @MainActor
    func testTheServersPageShowsItsConnectionAndID() throws {
        let t = try target()
        let app = launch(server: t)
        XCTAssertNil(try snapshot(app).serverID, "no ID before the first connection")
        element(app, "start.servers").tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        row.tap()
        let share = element(app, "servers.share.0")
        XCTAssertTrue(share.waitForExistence(timeout: 20), "the server's shares")
        var s = try waitFor(app) { $0.serverID != nil }
        XCTAssertEqual(s.serverID, String(repeating: "41", count: 16), "the ID pinned once the shares are listed")
        XCTAssertNil(s.serverOutcome, "listing shares isn't a share's connection")
        // Into the share (its connection is the last one), and back.
        share.tap()
        let folder = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'servers.folder.'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 20), "the share's folders")
        s = try waitFor(app) { $0.serverOutcome != nil }
        XCTAssertEqual(s.serverOutcome, "connected")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        // Back: the shares are listed again (the page's browser is pinned now).
        XCTAssertTrue(element(app, "servers.share.0").waitForExistence(timeout: 20), "the shares again")
        let info = element(app, "servers.info")
        XCTAssertTrue(info.waitForExistence(timeout: 5), "ⓘ on the server's shares")
        info.tap()
        let lock = element(app, "servers.info.lock")
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "the last connection's lock")
        XCTAssertTrue(lock.label.hasSuffix("Not encrypted"), lock.label)
        let proto = element(app, "servers.info.protocol")
        XCTAssertTrue(proto.exists && proto.label.contains("SMB 2"), "the protocol: \(proto.label)")
        let id = element(app, "servers.info.serverID")
        XCTAssertTrue(id.waitForExistence(timeout: 5), "the server ID")
        // (The row reads as one: "Server ID, …".)
        XCTAssertTrue(id.label.contains("41414141 41414141 41414141 41414141"), id.label)
        let text = element(app, "servers.info.serverIDText")
        XCTAssertTrue(id.label.contains("Reads as “AAAAAAAAAAAAAAAA”") || text.label.contains("Reads as “AAAAAAAAAAAAAAAA”"),
                      "\(id.label) / \(text.exists ? text.label : "no serverIDText")")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "servers-info"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Add Server: Connect is the test. A wrong password is refused with a
    /// message and nothing saved; the right one saves it and lands inside
    /// the server, and its row shows the lock.
    @MainActor
    func testAddServerConnectsFirstAndSavesOnlyWhatWorks() throws {
        let t = try target()
        let app = launch(server: nil)
        element(app, "start.servers").tap()
        let add = element(app, "servers.addEmpty")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Add Server… on an empty list")
        add.tap()
        fill(app, "servers.form.address", t.host)
        fill(app, "servers.form.user", t.user)
        fill(app, "servers.form.password", "not-the-password")
        let advanced = element(app, "servers.form.advanced")
        for _ in 0 ..< 4 where !(advanced.exists && advanced.isHittable) { app.swipeUp() }
        XCTAssertTrue(advanced.waitForExistence(timeout: 5), "Advanced, collapsed")
        advanced.tap()
        let port = element(app, "servers.form.port")
        for _ in 0 ..< 4 where !(port.exists && port.isHittable) { app.swipeUp() }
        fill(app, "servers.form.port", t.port, clear: 5)
        let connect = element(app, "servers.form.connect")
        XCTAssertTrue(connect.isEnabled, "Connect is on once it's filled in")
        let failure = element(app, "servers.form.failure")
        tapConnect(app) { failure.exists }
        XCTAssertTrue(failure.waitForExistence(timeout: 45), "the refusal is shown")
        XCTAssertEqual(try snapshot(app).servers, 0, "nothing saved")

        let password = element(app, "servers.form.password")
        for _ in 0 ..< 4 where !(password.exists && password.isHittable) { app.swipeDown() }
        fill(app, "servers.form.password", t.password, clear: 20)
        // The old refusal stays until the form takes the tap: done when it
        // goes, or the form does.
        tapConnect(app) { !failure.exists || !connect.exists }
        browseToShoot(app, t)
        XCTAssertTrue(element(app, "servers.browse.photos").waitForExistence(timeout: 20))
        let s = try snapshot(app)
        XCTAssertEqual(s.servers, 1)
        XCTAssertEqual(s.serverOutcome, "connected")
        XCTAssertEqual(s.serverEncrypted, false)
        // Back to the list: the row shows its lock, in words.
        let done = element(app, "servers.done")
        for _ in 0 ..< 5 where !done.exists { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        XCTAssertTrue(row.label.contains("Not encrypted"), "the row's lock: \(row.label)")
    }

    /// New Folder (the folder.badge.plus button) while browsing: an empty
    /// folder named as typed shows in the list at once, as "Empty".
    @MainActor
    func testNewFolderWhileBrowsing() throws {
        let t = try target()
        let app = launch(server: t)
        element(app, "start.servers").tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        row.tap()
        let share = element(app, "servers.share.0")
        XCTAssertTrue(share.waitForExistence(timeout: 20), "the server's shares")
        share.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'servers.folder.'"))
        let scratch = rows.matching(NSPredicate(format: "label CONTAINS 'scratch'")).firstMatch
        XCTAssertTrue(scratch.waitForExistence(timeout: 20), "the share's folders")
        scratch.tap()

        let newFolder = element(app, "servers.newFolder")
        XCTAssertTrue(newFolder.waitForExistence(timeout: 20), "New Folder once the folder is listed")
        XCTAssertEqual(newFolder.label, "New Folder")
        newFolder.tap()
        let name = "ui-\(UUID().uuidString.prefix(8))"
        // (An alert's controls don't carry their ids: found in the alert.)
        let alert = app.alerts["New Folder"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the New Folder alert")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the name field")
        XCTAssertFalse(alert.buttons["Create"].isEnabled, "Create waits for a name")
        field.typeText(name)
        alert.buttons["Create"].tap()
        // Removed after (the unit tests want scratch empty), on this Mac.
        if let root = ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST_ROOT"] {
            addTeardownBlock { try? FileManager.default.removeItem(atPath: "\(root)/scratch/\(name)") }
        }
        let made = rows.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 20), "the new folder listed")
        XCTAssertTrue(made.label.contains("Empty"), made.label)

        // The same name again: Create stays off.
        newFolder.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the New Folder alert again")
        alert.textFields.firstMatch.typeText(name)
        XCTAssertFalse(alert.buttons["Create"].isEnabled, "a name that's there can't be made")
        alert.buttons["Cancel"].tap()
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS %@", name)).count, 1, "listed once")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "servers-new-folder"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Server ⓘ → Test Speed…: a share's top level can't be picked; a new
    /// empty folder can. The test runs every setting (small files here),
    /// shows its table, and once decided the server remembers the result;
    /// the folder is left empty.
    @MainActor
    func testSpeedTestInANewEmptyFolder() throws {
        let t = try target()
        let app = launch(server: t, extra: ["-PhotoXSmallSpeedTest", "YES"])
        element(app, "start.servers").tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        row.tap()
        let info = element(app, "servers.info")
        XCTAssertTrue(info.waitForExistence(timeout: 20), "ⓘ on the server's shares")
        info.tap()
        let testSpeed = element(app, "servers.info.testSpeed")
        for _ in 0 ..< 4 where !(testSpeed.exists && testSpeed.isHittable) { app.swipeUp() }
        XCTAssertTrue(testSpeed.waitForExistence(timeout: 5), "Test Speed… on the server's page")
        testSpeed.tap()
        let choose = element(app, "servers.speed.choose")
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "Choose an Empty Folder…")
        choose.tap()

        let share = element(app, "servers.share.0")
        XCTAssertTrue(share.waitForExistence(timeout: 20), "the server's shares")
        share.tap()
        let here = element(app, "servers.speed.here")
        XCTAssertTrue(here.waitForExistence(timeout: 20), "Test in … at the share's top level")
        XCTAssertFalse(here.isEnabled, "never a share's top level")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'servers.folder.'"))
        let scratch = rows.matching(NSPredicate(format: "label CONTAINS 'scratch'")).firstMatch
        XCTAssertTrue(scratch.waitForExistence(timeout: 20), "the share's folders")
        scratch.tap()

        // A new empty folder for it.
        let newFolder = element(app, "servers.newFolder")
        XCTAssertTrue(newFolder.waitForExistence(timeout: 20), "New Folder")
        newFolder.tap()
        let alert = app.alerts["New Folder"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let name = "speed-\(UUID().uuidString.prefix(8))"
        alert.textFields.firstMatch.typeText(name)
        alert.buttons["Create"].tap()
        if let root = ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST_ROOT"] {
            addTeardownBlock { try? FileManager.default.removeItem(atPath: "\(root)/scratch/\(name)") }
        }
        let made = rows.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 20), "the new folder listed")
        made.tap()
        XCTAssertTrue(here.waitForExistence(timeout: 20), "Test in “\(name)”")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: here)
        waitForExpectations(timeout: 20)
        here.tap()

        let firstRow = element(app, "servers.speed.row.0")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 240), "the results table")
        XCTAssertTrue(element(app, "servers.speed.row.7").exists, "every setting")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "servers-speed-results"
        shot.lifetime = .keepAlways
        add(shot)
        let keep = element(app, "servers.speed.keep"), done = element(app, "servers.speed.done")
        let before = try snapshot(app).serverPlan
        if keep.exists { keep.tap() } else { done.tap() }
        let s = try waitFor(app, seconds: 10) { $0.serverSpeedSamples != nil }
        XCTAssertEqual(s.serverSpeedSamples, 8, "the result remembered")
        XCTAssertEqual(s.serverPlan, before, "Keep changes nothing else")
        // (Lower on the iPads' page: scrolled to.)
        let again = element(app, "servers.info.testSpeed")
        _ = element(app, "servers.info.page").waitForExistence(timeout: 5)
        // (Swiped on the list itself: elsewhere a swipe can resize the sheet.)
        for _ in 0 ..< 6 where !(again.exists && again.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(again.waitForExistence(timeout: 5), "back on the server's page")
        if let root = ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST_ROOT"] {
            let left = try FileManager.default.contentsOfDirectory(atPath: "\(root)/scratch/\(name)")
            XCTAssertEqual(left, [], "the folder is as it was")
        }
    }

    /// Open-Source Licences, the About sheet's last row (Settings ends with
    /// the same row): the page names libsmb2's licence and changes, where
    /// its source is (and the offer to provide it), and shows the LGPL text. (Here with Servers: it's libsmb2's notice.)
    @MainActor
    func testOpenSourceLicencesFromTheVersion() throws {
        let app = launch(server: nil)
        let version = app.buttons.matching(NSPredicate(format: "identifier == 'start.version'")).firstMatch
        if version.waitForExistence(timeout: 5) {
            version.tap()
            let row = element(app, "about.licenses")
            for _ in 0 ..< 4 where !(row.exists && row.isHittable) { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Open-Source Licences in the About sheet")
            row.tap()
            let modified = element(app, "licenses.libsmb2.modified")
            // Lower down on some screens (a list makes rows as they show).
            XCTAssertTrue(element(app, "licenses.apache").waitForExistence(timeout: 5), "the licences page")
            XCTAssertTrue(element(app, "licenses.repository").exists, "the link to PhotoX's repository")
            // (Swiped on the list itself: elsewhere a swipe can resize the sheet.)
            let list = app.collectionViews.firstMatch
            for _ in 0 ..< 8 where !modified.exists { list.swipeUp() }
            XCTAssertTrue(modified.waitForExistence(timeout: 5), "libsmb2's notice")
            XCTAssertTrue(modified.label.contains("modified version of libsmb2"), modified.label)
            // Which commit holds this build's source, and the offer to provide it.
            let offer = element(app, "licenses.libsmb2.offer")
            for _ in 0 ..< 8 where !offer.exists { list.swipeUp() }
            XCTAssertTrue(offer.waitForExistence(timeout: 5), "the source offer")
            XCTAssertTrue(offer.label.contains("at least three years") || offer.label.contains("no published commit"), offer.label)
            let lgpl = element(app, "licenses.lgpl")
            for _ in 0 ..< 8 where !(lgpl.exists && lgpl.isHittable) { list.swipeUp() }
            lgpl.tap()
            // The bundled file's first paragraph, a paragraph per text.
            let first = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Used by PhotoX'")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5), "the LGPL file's text")
        } else {
            XCTFail("the version button on the start screen")
        }
    }

    @MainActor
    private func fill(_ app: XCUIApplication, _ id: String, _ text: String, clear: Int = 0) {
        let field = element(app, id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "\(id) missing")
        // At the right end, so the cursor goes after what's there and
        // deleting clears it (Port is right-aligned).
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if clear > 0 { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: clear)) }
        field.typeText(text)
    }
}
