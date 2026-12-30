import XCTest

/// A folder with subfolders: the question, dividers, folding, the Folders
/// filter and the folder page.
final class FolderTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var photoCount: Int?
        var shown: Int?
        var viewerStem: String?
        var sections: String?
        var folded: String?
        var filterFolders: String?
    }

    @MainActor
    private func launch(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", fixture, "-PhotoXResetGrid", "YES"]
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
    func testDividersFoldAndOpen() throws {
        let app = launch("tree")
        try waitFor(app, "three folders") { $0.sections == "Day 1:30,Day 2/Sunset:8,Day 10:12" }
        let first = element(app, "grid.folder.0")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.label, "Day 1, 30 photos")
        shot(app, "folders-grid")
        // One away, by its divider: the next one comes up.
        first.tap()
        try waitFor(app, "Day 1 folded") { $0.folded == "Day 1" && $0.shown == 50 }
        XCTAssertTrue(element(app, "grid.folder.1").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "grid.tile.Day 1/DSC00001").exists)
        // Collapse All is in the header, on the save status's line.
        XCTAssertEqual(element(app, "grid.folders.all").frame.midY, element(app, "grid.saveStatus").frame.midY, accuracy: 3)
        XCTAssertLessThan(element(app, "grid.folders.all").frame.maxY, first.frame.minY)
        // All of them: the grid is a list of folders.
        element(app, "grid.folders.all").tap()
        try waitFor(app, "all folded") { $0.sections == "Day 1:0,Day 2/Sunset:0,Day 10:0" }
        let last = element(app, "grid.folder.2")
        XCTAssertTrue(last.isHittable)
        shot(app, "folders-collapsed")
        element(app, "grid.folders.all").tap()
        try waitFor(app, "all open again") { $0.folded == "" && $0.sections == "Day 1:30,Day 2/Sunset:8,Day 10:12" }
        element(app, "grid.folders.all").tap()
        try waitFor(app, "all folded again") { $0.sections == "Day 1:0,Day 2/Sunset:0,Day 10:0" }
        last.tap()
        let tile = element(app, "grid.tile.Day 10/DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        // Back from the viewer in a folded folder: it's open, the photo in view.
        tile.tap()
        try waitFor(app, "the viewer") { $0.viewerStem == "Day 10/DSC00001" }
        let image = element(app, "viewer.image")
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        image.swipeRight()
        try waitFor(app, "the folder before") { $0.viewerStem == "Sunset/DSC00008" }
        shot(app, "folders-viewer")
        element(app, "viewer.close").tap()
        try waitFor(app, "its folder is open") { $0.viewerStem == nil && $0.folded == "Day 1" }
        XCTAssertTrue(element(app, "grid.tile.Sunset/DSC00008").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "grid.tile.Sunset/DSC00008").isHittable)
    }

    @MainActor
    func testTheFoldersFilterAndThePage() throws {
        let app = launch("tree")
        try waitFor(app, "three folders") { $0.photoCount == 50 }
        element(app, "grid.filter").tap()
        let chip = element(app, "filter.folders")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        let row = element(app, "folders.1")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        shot(app, "folders-filter-list")
        row.tap()
        try waitFor(app, "one folder") { $0.filterFolders == "Day 2/Sunset" && $0.sections == "Day 2/Sunset:8" }
        // The other ones again, from the list's first row.
        element(app, "folders.all").tap()
        try waitFor(app, "all") { $0.filterFolders == "" && $0.shown == 50 }
        // Out of the list: a popover's outside, or the sheet's drag.
        if app.otherElements["PopoverDismissRegion"].exists {
            app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        } else {
            element(app, "folders.all").swipeDown(velocity: .fast)
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        // The folder page lists them; a tap goes there.
        element(app, "location.chip").tap()
        let last = element(app, "folderInfo.folder.2")
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 6 where !(last.exists && last.isHittable) { list.swipeUp() }
        shot(app, "folders-page")
        last.tap()
        XCTAssertTrue(element(app, "grid.folder.2").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "grid.folder.2").isHittable, "scrolled to it")
    }

    @MainActor
    func testAFolderWithItsOwnPhotosAsks() throws {
        let app = launch("tree:own")
        let with = element(app, "ask.withSubfolders")
        XCTAssertTrue(with.waitForExistence(timeout: 20))
        XCTAssertTrue(with.label.contains("52 photos, 3 subfolders"), with.label)
        XCTAssertTrue(element(app, "ask.thisFolder").label.contains("2 photos"))
        shot(app, "folders-question")
        with.tap()
        try waitFor(app, "everything") { $0.photoCount == 52 && $0.sections?.hasPrefix(":2,Day 1:30") == true }
        shot(app, "folders-own-photos")
    }

    @MainActor
    func testThisFolderOnlyAndCancel() throws {
        let app = launch("tree:own")
        let this = element(app, "ask.thisFolder")
        XCTAssertTrue(this.waitForExistence(timeout: 20))
        this.tap()
        try waitFor(app, "its own photos") { $0.photoCount == 2 && $0.sections == "-:2" }
        XCTAssertFalse(element(app, "grid.folders.all").exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(this.waitForExistence(timeout: 20))
        element(app, "indexing.cancel").tap()
        try waitFor(app, "the start screen") { $0.screen == "start" }
    }

    /// A card shows dividers once its page's switch is on.
    @MainActor
    func testACardByFolder() throws {
        let app = launch("card")
        try waitFor(app, "one list") { $0.sections == "-:5" }
        element(app, "location.chip").tap()
        let toggle = app.switches["folderInfo.byFolder"].firstMatch
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 6 where !(toggle.exists && toggle.isHittable) { list.swipeUp() }
        toggle.switches.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        try waitFor(app, "a divider for each") { $0.sections == "DCIM/100MSDCF:3,DCIM/101MSDCF:2" }
        XCTAssertTrue(element(app, "grid.folder.1").waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "grid.folder.1").label, "101MSDCF, 2 photos")
        shot(app, "card-by-folder")
    }

    /// With the filter bar open, no pick there moves the header, the bar or
    /// Collapse All in it, also when only one folder is left, or nothing.
    @MainActor
    func testFilteringMovesNothing() throws {
        let app = launch("tree")
        try waitFor(app, "three folders") { $0.photoCount == 50 }
        element(app, "grid.filter").tap()
        let four = element(app, "filter.kind.4"), five = element(app, "filter.kind.5")
        XCTAssertTrue(four.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)   // the bar has slid in
        let ids = ["location.chip", "filter.kind.unrated", "shoot.stats", "grid.folders.count", "grid.folders.all"]
        let before = ids.map { element(app, $0).frame }
        let status = element(app, "grid.saveStatus").frame.midY
        XCTAssertEqual(element(app, "grid.folders.count").label, "3 folders")

        four.tap()
        try waitFor(app, "one folder left") { $0.sections == "Day 2/Sunset:1" }
        XCTAssertEqual(element(app, "shoot.shown").label, "1 of 50 photos")
        XCTAssertEqual(ids.map { element(app, $0).frame }, before, "one folder left")
        XCTAssertEqual(element(app, "grid.saveStatus").frame.midY, status, accuracy: 0.5)
        XCTAssertEqual(element(app, "shoot.stats").label, "1 rated, 0 rejected, 49 unrated")
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "folders-filtered-steady")

        four.tap()
        five.tap()
        try waitFor(app, "nothing left") { $0.shown == 0 }
        XCTAssertTrue(element(app, "grid.empty").waitForExistence(timeout: 5))
        XCTAssertEqual(ids.map { element(app, $0).frame }, before, "nothing left")
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "folders-filtered-empty")
        element(app, "grid.empty.reset").tap()
        try waitFor(app, "all again") { $0.shown == 50 }
        XCTAssertEqual(ids.map { element(app, $0).frame }, before, "all again")
    }
}
