import XCTest

/// A camera card opened as one shoot: names with their folder, what's left
/// out, a folder that can't be read, ratings and Export.
final class CardTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var photoCount: Int?
        var rated: Int?
        var unsaved: Int?
        var viewerStem: String?
        var exportPhotos: Int?
    }

    @MainActor
    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture"] + arguments
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, _ done: (Snapshot) -> Bool) throws {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 20))
        var last: Snapshot?
        for _ in 0 ..< 80 {
            let now = try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element.value as? String).utf8))
            if done(now) { return }
            last = now
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("\(what): \(String(describing: last))")
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testACardIsOneShoot() throws {
        let app = launch("card", "-PhotoXExportTarget", "empty")
        try waitFor(app, "both camera folders") { $0.photoCount == 5 && $0.rated == 1 }
        XCTAssertEqual(element(app, "card.notShown").label, "Not shown: 2 videos, 1 other folder")
        XCTAssertFalse(element(app, "card.note").exists, "nothing went wrong")
        shot(app, "card-grid")
        // The second folder's first photo, by its shown name.
        let tile = element(app, "grid.tile.101/DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertTrue(tile.label.hasPrefix("101/DSC00001"), tile.label)
        tile.tap()
        try waitFor(app, "its viewer") { $0.viewerStem == "101/DSC00001" }
        shot(app, "card-viewer")
        element(app, "viewer.close").tap()
        try waitFor(app, "the grid") { $0.viewerStem == nil }

        element(app, "location.chip").tap()
        let camera = element(app, "folderInfo.camera.100MSDCF")
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 6 where !camera.exists { list.swipeUp() }
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        XCTAssertTrue(camera.label.contains("3 photos"), camera.label)
        shot(app, "card-folder-info")
        app.buttons["Done"].firstMatch.tap()

        XCTAssertTrue(element(app, "grid.export").waitForExistence(timeout: 5))
        element(app, "grid.export").tap()
        try waitFor(app, "Export") { $0.exportPhotos == 5 }
        XCTAssertTrue(element(app, "export.cameraFolders").label.contains("2 camera folders"))
        XCTAssertTrue(element(app, "export.notIncluded").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "export.notIncluded").label.contains("2 videos, 1 other folder"))
        shot(app, "card-export")
    }

    @MainActor
    func testAFolderThatCantBeReadIsSaid() throws {
        let app = launch("card:locked")
        try waitFor(app, "the readable folders") { $0.photoCount == 5 }
        let note = element(app, "card.note")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertEqual(note.label, "102MSDCF couldn’t be read, so its photos aren’t shown.")
        shot(app, "card-unreadable")
        element(app, "card.tryAgain").tap()
        // The app made the folder readable meanwhile (a test launch does).
        try waitFor(app, "open again, with its photo") { $0.photoCount == 6 }
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "grid.tile.102/DSC00001").exists)
    }
}
