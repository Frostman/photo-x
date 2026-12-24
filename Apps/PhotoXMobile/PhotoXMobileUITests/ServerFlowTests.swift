import XCTest

/// Saved servers beyond the basics (ServersTests): signing in, Remember
/// Password across a relaunch, editing, removing (and its refusal while a
/// shoot from it is open), another server at the address, typing a share,
/// opening at the shares, rating and exporting on a server. Against the
/// throwaway test server on this Mac (`just mobile-ui` starts it:
/// TEST_RUNNER_PHOTOX_SMB_TEST,
/// `127.0.0.1:port:share:user:password`, with `shoot` of 6 photos and an
/// empty `scratch`). What a test makes in `scratch` is uniquely named and
/// removed after; `shoot` is only read.
final class ServerFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var photoCount: Int?
        var rated: Int?
        var unsaved: Int?
        var servers: Int
        var serverOutcome: String?
        var serverName: String?
        var serverRemembers: Bool?
        var serverID: String?
        var serverSignInNeeded: Bool?
        var shootOnServer: Bool
        var exportPhotos: Int?
        var exportFiles: Int?
        var exportTarget: String?
        var exportScanning: Bool?
        var exportExisting: Int?
        var exportIdentical: Int?
        var exportState: String?
        var exportCopied: Int?
        var exportFailure: String?
    }

    private struct Target {
        var host: String
        var port: String
        var share: String
        var user: String
        var password: String
        /// The folder the server serves, on this Mac.
        var root: String
    }

    private struct Missing: Error, CustomStringConvertible { let description: String }

    /// The test server, or a skip; a failure when the run started one.
    private func target() throws -> Target {
        let env = ProcessInfo.processInfo.environment
        func missing(_ why: String) -> Error {
            env["PHOTOX_SMB_TEST_REQUIRED"] == "1" ? Missing(description: why) : XCTSkip(why)
        }
        guard let spec = env["PHOTOX_SMB_TEST"], let root = env["PHOTOX_SMB_TEST_ROOT"] else {
            throw missing("no test server named")
        }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, parts[0] == "127.0.0.1" else { throw missing("PHOTOX_SMB_TEST must name 127.0.0.1") }
        // Only the throwaway server's own folder (made by smb-test-server.sh).
        var isFolder: ObjCBool = false
        guard root.contains("/build/smb/share-"),
              FileManager.default.fileExists(atPath: "\(root)/scratch", isDirectory: &isFolder), isFolder.boolValue else {
            throw missing("PHOTOX_SMB_TEST_ROOT must be the test server's build/smb/share-… folder")
        }
        return Target(host: parts[0], port: parts[1], share: parts[2], user: parts[3], password: parts[4], root: root)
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
    private func waitFor(_ app: XCUIApplication, seconds: Double = 30, _ what: String,
                         _ done: (Snapshot) -> Bool) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(seconds)
        var s = try snapshot(app)
        while !done(s), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            s = try snapshot(app)
        }
        XCTAssertTrue(done(s), "\(what): \(s)")
        return s
    }

    /// Launches with the test server saved as "Test server": signed in,
    /// or (`password: false`) waiting for Sign In; or (`kept`) with what
    /// the last launch saved, and nothing added.
    @MainActor
    private func launch(_ t: Target, password: Bool = true, kept: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"] + extra
            + (kept ? ["-PhotoXKeepServers", "YES"]
                    : ["-PhotoXServer", "\(t.host):\(t.port):\(t.user):\(password ? t.password : "")"])
        app.launch()
        XCTAssertTrue(element(app, "start.servers").waitForExistence(timeout: 10), "Servers on the start screen")
        return app
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Start → Servers → the saved server's row.
    @MainActor
    private func serverRow(_ app: XCUIApplication) -> XCUIElement {
        element(app, "start.servers").tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        return row
    }

    /// The server's shares (just opened), then its page (ⓘ).
    @MainActor
    private func openInfo(_ app: XCUIApplication) {
        let info = element(app, "servers.info")
        XCTAssertTrue(info.waitForExistence(timeout: 20), "ⓘ on the server's shares")
        info.tap()
        XCTAssertTrue(element(app, "servers.info.page").waitForExistence(timeout: 5), "the server's page")
    }

    /// A row on the server's page, scrolled to (lower rows start offscreen
    /// on the iPads), then tapped.
    @MainActor
    private func tapOnPage(_ app: XCUIApplication, _ id: String) {
        let item = element(app, id)
        // (Swiped on the list itself: elsewhere a swipe can resize the sheet.)
        for _ in 0 ..< 6 where !(item.exists && item.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(id) on the server's page")
        item.tap()
    }

    @MainActor
    private func scrollTo(_ app: XCUIApplication, _ item: XCUIElement) {
        // (Swiped on the list itself: elsewhere a swipe can resize the sheet.)
        for _ in 0 ..< 5 where !(item.exists && item.isHittable) { app.collectionViews.firstMatch.swipeUp() }
    }

    @MainActor
    private func fill(_ app: XCUIApplication, _ id: String, _ text: String, clear: Int = 0) {
        let field = element(app, id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "\(id) missing")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        if clear > 0 { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: clear)) }
        field.typeText(text)
    }

    /// The rows of the folder on screen.
    @MainActor
    private func folderRow(_ app: XCUIApplication, containing name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'servers.folder.'"))
            .matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    /// From the server's shares into `path` ("scratch/x"), folder by folder.
    @MainActor
    private func browse(_ app: XCUIApplication, _ t: Target, to path: String) {
        let share = element(app, "servers.share.0")
        XCTAssertTrue(share.waitForExistence(timeout: 20), "the server's shares")
        share.tap()
        for part in path.split(separator: "/") {
            let row = folderRow(app, containing: String(part))
            XCTAssertTrue(row.waitForExistence(timeout: 20), "\(part) listed")
            row.tap()
        }
    }

    /// A copy of the share's `shoot` in `scratch/<prefix>-<id>` (made on
    /// this Mac, removed after the test); its name.
    private func scratchShoot(_ t: Target, _ prefix: String) throws -> String {
        let name = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())"
        let fm = FileManager.default
        let folder = "\(t.root)/scratch/\(name)"
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: folder) }
        for file in try fm.contentsOfDirectory(atPath: "\(t.root)/shoot") where !file.hasPrefix(".") {
            try fm.copyItem(atPath: "\(t.root)/shoot/\(file)", toPath: "\(folder)/\(file)")
        }
        return name
    }

    // MARK: Signing in

    /// A saved server without its password: its row says so, tapping it
    /// asks for it; a wrong one is refused and said, the right one opens
    /// the server's shares and the row stops asking.
    @MainActor
    func testSignInWhenThePasswordIsNeeded() throws {
        let t = try target()
        let app = launch(t, password: false)
        XCTAssertEqual(try snapshot(app).serverSignInNeeded, true)
        let row = serverRow(app)
        XCTAssertTrue(row.label.contains("Password needed"), row.label)
        row.tap()
        let password = element(app, "servers.signIn.password")
        XCTAssertTrue(password.waitForExistence(timeout: 5), "Sign In")
        let submit = element(app, "servers.signIn.submit")
        XCTAssertFalse(submit.isEnabled, "Sign In waits for a password")
        fill(app, "servers.signIn.password", "not-the-password")
        submit.tap()
        let failure = element(app, "servers.signIn.failure")
        XCTAssertTrue(failure.waitForExistence(timeout: 30), "the refusal")
        // (A real server says it didn't accept them; the test server drops
        // the connection instead: "Can't reach".)
        XCTAssertTrue(failure.label.contains("didn’t accept") || failure.label.contains("Can’t reach"), failure.label)
        XCTAssertEqual(try snapshot(app).serverSignInNeeded, true)
        shot(app, "servers-sign-in-refused")

        fill(app, "servers.signIn.password", t.password, clear: 20)
        element(app, "servers.signIn.submit").tap()
        let s = try waitFor(app, "signed in") { $0.serverSignInNeeded == false }
        XCTAssertEqual(s.serverOutcome, "connected")
        XCTAssertNotNil(s.serverID, "pinned at the sign-in")
        // Back on the list, the row no longer asks.
        let done = element(app, "servers.done")
        for _ in 0 ..< 4 where !element(app, "servers.row.0").exists {
            if done.exists, element(app, "servers.add").exists { break }
            app.navigationBars.firstMatch.buttons.firstMatch.tap()
        }
        let after = element(app, "servers.row.0")
        XCTAssertTrue(after.waitForExistence(timeout: 5), "back on the list")
        XCTAssertFalse(after.label.contains("Password needed"), after.label)
    }

    /// Remember Password, across a relaunch: on (the default), PhotoX
    /// still has it; turned off in Edit Server, it asks again.
    @MainActor
    func testRememberPasswordAcrossARelaunch() throws {
        let t = try target()
        var app = launch(t)
        XCTAssertEqual(try snapshot(app).serverRemembers, true)
        app.terminate()

        app = launch(t, kept: true)
        var s = try snapshot(app)
        XCTAssertEqual(s.servers, 1, "kept from the last launch")
        XCTAssertEqual(s.serverSignInNeeded, false, "remembered")
        serverRow(app).tap()
        openInfo(app)
        tapOnPage(app, "servers.info.edit")
        let remember = element(app, "servers.form.remember")
        XCTAssertTrue(remember.waitForExistence(timeout: 5))
        remember.switches.firstMatch.exists ? remember.switches.firstMatch.tap() : remember.tap()
        let save = element(app, "servers.form.connect")
        XCTAssertTrue(save.isEnabled, "Save")
        save.tap()
        s = try waitFor(app, "saved without remembering") { $0.serverRemembers == false }
        XCTAssertEqual(s.serverSignInNeeded, false, "the password stays until PhotoX quits")
        app.terminate()

        app = launch(t, kept: true)
        s = try snapshot(app)
        XCTAssertEqual(s.servers, 1)
        XCTAssertEqual(s.serverRemembers, false)
        XCTAssertEqual(s.serverSignInNeeded, true, "asked for again after a relaunch")
        let row = serverRow(app)
        XCTAssertTrue(row.label.contains("Password needed"), row.label)
        row.tap()
        XCTAssertTrue(element(app, "servers.signIn.password").waitForExistence(timeout: 5), "Sign In")
    }

    // MARK: Edit and Remove

    /// Edit Server: a new name saves at once; a new password connects
    /// first, and a wrong one is refused without changing anything.
    @MainActor
    func testEditServerRenamesAtOnceAndChecksANewPassword() throws {
        let t = try target()
        let app = launch(t)
        serverRow(app).tap()
        openInfo(app)
        tapOnPage(app, "servers.info.edit")
        fill(app, "servers.form.name", "Studio NAS", clear: 30)
        element(app, "servers.form.connect").tap()
        _ = try waitFor(app, "renamed") { $0.serverName == "Studio NAS" }

        XCTAssertTrue(element(app, "servers.info.page").waitForExistence(timeout: 5), "back on the server's page")
        tapOnPage(app, "servers.info.edit")
        fill(app, "servers.form.password", "not-the-password")
        element(app, "servers.form.connect").tap()
        let failure = element(app, "servers.form.failure")
        XCTAssertTrue(failure.waitForExistence(timeout: 30), "a wrong new password is refused")
        XCTAssertTrue(failure.label.contains("didn’t accept") || failure.label.contains("Can’t reach"), failure.label)
        let after = try snapshot(app)
        XCTAssertEqual(after.serverSignInNeeded, false, "the old password is kept")
        XCTAssertEqual(after.serverName, "Studio NAS", "nothing else changed")

        let password = element(app, "servers.form.password")
        for _ in 0 ..< 4 where !(password.exists && password.isHittable) { app.swipeDown() }
        fill(app, "servers.form.password", t.password, clear: 20)
        element(app, "servers.form.connect").tap()
        XCTAssertTrue(element(app, "servers.info.page").waitForExistence(timeout: 30), "saved: back on the server's page")
        let s = try snapshot(app)
        XCTAssertEqual(s.serverName, "Studio NAS")
        XCTAssertEqual(s.serverOutcome, "connected")
    }

    /// Remove Server from its page: asked first; then it's gone (the list
    /// is empty) and nothing on the server changed.
    @MainActor
    func testRemoveServerAsksFirst() throws {
        let t = try target()
        let app = launch(t)
        serverRow(app).tap()
        openInfo(app)
        tapOnPage(app, "servers.info.remove")
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove Server'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "asked first")
        XCTAssertEqual(try snapshot(app).servers, 1, "nothing removed yet")
        shot(app, "servers-remove")
        confirm.tap()
        _ = try waitFor(app, "removed") { $0.servers == 0 }
        XCTAssertTrue(element(app, "servers.addEmpty").waitForExistence(timeout: 5), "the empty list")
        let left = try FileManager.default.contentsOfDirectory(atPath: "\(t.root)/shoot")
        XCTAssertEqual(left.filter { !$0.hasPrefix(".") }.count, 7, "the server's files untouched")
        // Gone for good: not back after a relaunch.
        app.terminate()
        let again = launch(t, kept: true)
        XCTAssertEqual(try snapshot(again).servers, 0)
    }

    /// Remove Server while a shoot from it is open (here, from the shoot's
    /// own window, through Export → Saved Server): refused with an alert
    /// that names the shoot and the window; nothing is asked or removed.
    @MainActor
    func testRemoveServerIsRefusedWhileItsShootIsOpen() throws {
        let t = try target()
        let app = launch(t)
        serverRow(app).tap()
        browse(app, t, to: "shoot")
        let open = element(app, "servers.open")
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Open “shoot”")
        open.tap()
        _ = try waitFor(app, "the shoot opened") { $0.screen == "shoot" && $0.shootOnServer }

        let export = element(app, "grid.export")
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        export.tap()
        let choose = element(app, "export.chooseServer")
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "Saved Server…")
        choose.tap()
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
        row.tap()
        openInfo(app)
        tapOnPage(app, "servers.info.remove")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "refused at once, with an alert")
        XCTAssertTrue(alert.label.contains("Can’t Remove"), alert.label)
        let message = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'is open in this window'")).firstMatch
        XCTAssertTrue(message.exists, "names the shoot and the window")
        XCTAssertTrue(message.label.contains("“shoot”"), message.label)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == 'Remove Server'")).firstMatch.exists, "not asked")
        shot(app, "servers-remove-refused")
        alert.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(element(app, "servers.info.page").waitForExistence(timeout: 5), "back on the server's page")
        let s = try snapshot(app)
        XCTAssertEqual(s.servers, 1, "not removed")
        XCTAssertEqual(s.screen, "shoot")
    }

    // MARK: Another server

    /// Another server at the saved address (its ID isn't the pinned one):
    /// its shares aren't listed, it says why, the row says so, and the
    /// server's page offers Try Again (still refused here).
    @MainActor
    func testAnotherServerAtTheAddressIsRefused() throws {
        let t = try target()
        let app = launch(t, extra: ["-PhotoXServerID", "00112233445566778899aabbccddeeff"])
        serverRow(app).tap()
        let error = element(app, "servers.browse.error")
        XCTAssertTrue(error.waitForExistence(timeout: 30), "refused")
        XCTAssertTrue(error.label.contains("isn’t the same server"), error.label)
        XCTAssertFalse(element(app, "servers.share.0").exists, "no shares listed")
        let s = try waitFor(app, "noted") { $0.serverOutcome == "notTheSameServer" }
        XCTAssertEqual(s.serverID, "00112233445566778899aabbccddeeff", "the pin is kept")
        shot(app, "servers-not-the-same")
        openInfo(app)
        tapOnPage(app, "servers.info.tryAgain")
        // Back on the list, the row says so (Try Again looked and was refused again).
        for _ in 0 ..< 4 where !element(app, "servers.row.0").exists { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        let row = element(app, "servers.row.0")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "back on the list")
        expectation(for: NSPredicate(format: "label CONTAINS 'Not the same server'"), evaluatedWith: row)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(try snapshot(app).serverOutcome, "notTheSameServer", "still another server")
    }

    // MARK: Browsing

    /// A share typed by name opens like a listed one.
    @MainActor
    func testATypedShareOpens() throws {
        let t = try target()
        let app = launch(t)
        serverRow(app).tap()
        XCTAssertTrue(element(app, "servers.share.0").waitForExistence(timeout: 20), "the server's shares")
        let open = element(app, "servers.browse.openTyped")
        scrollTo(app, element(app, "servers.browse.typedShare"))
        fill(app, "servers.browse.typedShare", t.share)
        XCTAssertTrue(open.isEnabled, "Open Share once a name is typed")
        open.tap()
        XCTAssertTrue(folderRow(app, containing: "shoot").waitForExistence(timeout: 20), "the share's folders")
        XCTAssertTrue(folderRow(app, containing: "scratch").exists)
    }

    /// A server opens at its shares, even after a folder in it was opened
    /// (and after a relaunch): never deep in the last folder.
    @MainActor
    func testTheServerOpensAtItsShares() throws {
        let t = try target()
        var app = launch(t)
        serverRow(app).tap()
        browse(app, t, to: "shoot")
        let open = element(app, "servers.open")
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Open “shoot”")
        open.tap()
        _ = try waitFor(app, "the shoot opened") { $0.screen == "shoot" && $0.shootOnServer }
        app.terminate()

        app = launch(t, kept: true)
        serverRow(app).tap()
        XCTAssertTrue(element(app, "servers.share.0").waitForExistence(timeout: 20), "the server's shares")
        XCTAssertFalse(element(app, "servers.browse.photos").exists, "not in the last folder")
        XCTAssertFalse(element(app, "servers.open").exists)
        XCTAssertFalse(app.navigationBars.buttons.matching(NSPredicate(format: "label == 'shoot'")).firstMatch.exists, "nothing deeper to go back from")
    }

    // MARK: Rating and exporting

    /// A rating on a server shoot lands in its sidecar on the server (and
    /// only that file is added).
    @MainActor
    func testARatingOnAServerShootIsSavedThere() throws {
        let t = try target()
        let name = try scratchShoot(t, "rate")
        let app = launch(t)
        serverRow(app).tap()
        browse(app, t, to: "scratch/\(name)")
        let open = element(app, "servers.open")
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Open “\(name)”")
        open.tap()
        var s = try waitFor(app, "the shoot opened") { $0.screen == "shoot" && $0.photoCount == 6 }
        XCTAssertTrue(s.shootOnServer)
        let tile = element(app, "grid.tile.DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let star = element(app, "rating.star")
        XCTAssertTrue(star.waitForExistence(timeout: 20))
        star.tap()
        s = try waitFor(app, "saved") { $0.rated == 1 && $0.unsaved == 0 }
        let folder = "\(t.root)/scratch/\(name)"
        let sidecar = try String(contentsOfFile: "\(folder)/DSC00001.xmp", encoding: .utf8)
        let stars = (1 ... 5).filter { sidecar.contains("xmp:Rating=\"\($0)\"") || sidecar.contains("<xmp:Rating>\($0)<") }
        XCTAssertEqual(stars.count, 1, "one star rating in the sidecar: \(sidecar)")
        XCTAssertTrue(element(app, "score.pill").exists || element(app, "rating.star").exists, "the viewer still shows the rating controls")
        // The originals are as they were (invariant 1).
        for file in try FileManager.default.contentsOfDirectory(atPath: "\(t.root)/shoot") where !file.hasPrefix(".") {
            XCTAssertEqual(FileManager.default.contents(atPath: "\(folder)/\(file)"),
                           FileManager.default.contents(atPath: "\(t.root)/shoot/\(file)"), "\(file) unchanged")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder)
        XCTAssertEqual(names.filter { $0.hasSuffix(".xmp") }, ["DSC00001.xmp"], "\(names)")
        XCTAssertTrue(names.filter { $0.hasPrefix(".") }.isEmpty, "no temp file left: \(names)")
    }

    /// A rating on a server shoot that can't be saved (the folder was
    /// removed on the server meanwhile) waits, shown by the persistent
    /// banner: never dropped, and nothing is made on the server.
    @MainActor
    func testARatingThatCantBeSavedOnAServerWaitsVisibly() throws {
        let t = try target()
        let name = try scratchShoot(t, "gone")
        let app = launch(t)
        serverRow(app).tap()
        browse(app, t, to: "scratch/\(name)")
        let open = element(app, "servers.open")
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Open “\(name)”")
        open.tap()
        _ = try waitFor(app, "the shoot opened") { $0.screen == "shoot" && $0.photoCount == 6 }
        let tile = element(app, "grid.tile.DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let star = element(app, "rating.star")
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        let folder = "\(t.root)/scratch/\(name)"
        try FileManager.default.removeItem(atPath: folder)
        star.tap()
        _ = try waitFor(app, seconds: 60, "the rating waits") { ($0.unsaved ?? 0) == 1 }
        element(app, "viewer.close").tap()
        let banner = element(app, "banner.unsaved")
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "the persistent banner")
        shot(app, "servers-rating-waits")
        XCTAssertEqual(try snapshot(app).unsaved, 1, "still waiting, not dropped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder), "nothing made on the server")
    }

    /// Export → Saved Server…: browse to a new folder made there, Export to
    /// it, and the copies land on the server; exporting again finds them
    /// all already there.
    @MainActor
    func testExportToASavedServerFolder() throws {
        let t = try target()
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-PhotoXFixtureSidecars", "2",
                               "-PhotoXServer", "\(t.host):\(t.port):\(t.user):\(t.password)"]
        app.launch()
        _ = try waitFor(app, "the shoot opened") { $0.screen == "shoot" }
        let name = "export-\(UUID().uuidString.prefix(8).lowercased())"
        let folder = "\(t.root)/scratch/\(name)"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: folder) }

        func chooseFolder(new: Bool) throws {
            let export = element(app, "grid.export")
            XCTAssertTrue(export.waitForExistence(timeout: 10))
            export.tap()
            _ = try waitFor(app, "the Export page") { $0.exportPhotos != nil }
            let choose = element(app, "export.chooseServer")
            XCTAssertTrue(choose.waitForExistence(timeout: 5), "Saved Server…")
            choose.tap()
            let row = element(app, "servers.row.0")
            XCTAssertTrue(row.waitForExistence(timeout: 5), "the saved server")
            row.tap()
            browse(app, t, to: "scratch")
            if new {
                let newFolder = element(app, "servers.newFolder")
                XCTAssertTrue(newFolder.waitForExistence(timeout: 20), "New Folder")
                newFolder.tap()
                let alert = app.alerts["New Folder"]
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                alert.textFields.firstMatch.typeText(name)
                alert.buttons["Create"].tap()
            }
            let made = folderRow(app, containing: name)
            XCTAssertTrue(made.waitForExistence(timeout: 20), "\(name) listed")
            made.tap()
            let here = element(app, "servers.exportHere")
            XCTAssertTrue(here.waitForExistence(timeout: 20), "Export to “\(name)”")
            here.tap()
        }

        try chooseFolder(new: true)
        var s = try waitFor(app, "the server folder chosen and read") {
            $0.exportTarget == name && $0.exportScanning == false && $0.exportFiles == 14
        }
        XCTAssertEqual(s.exportExisting, 0)
        shot(app, "servers-export-ready")
        element(app, "export.start").tap()
        s = try waitFor(app, seconds: 60, "exported") { $0.exportState == "done" }
        XCTAssertEqual(s.exportCopied, 14)
        XCTAssertNil(s.exportFailure)
        let copied = try FileManager.default.contentsOfDirectory(atPath: folder)
        XCTAssertEqual(copied.filter { !$0.hasPrefix(".") }.count, 14, "\(copied)")
        XCTAssertTrue(copied.filter { $0.hasPrefix(".") }.isEmpty, "no temp names left: \(copied)")
        element(app, "export.done").tap()

        // Again into the same folder: all there already.
        try chooseFolder(new: false)
        s = try waitFor(app, "the folder read again") { $0.exportTarget == name && $0.exportScanning == false }
        XCTAssertEqual(s.exportIdentical, 14, "every file already there")
    }
}
