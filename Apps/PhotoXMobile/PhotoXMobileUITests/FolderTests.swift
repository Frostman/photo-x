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
        var gridColumns: Int?
    }

    @MainActor
    private func read(_ app: XCUIApplication) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element(app, "test.snapshot").value as? String).utf8))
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

    /// Touch and hold on a divider: the same as the header's button, from
    /// anywhere in the grid.
    @MainActor
    func testTouchAndHoldOnADivider() throws {
        let app = launch("tree")
        try waitFor(app, "three folders") { $0.sections == "Day 1:30,Day 2/Sunset:8,Day 10:12" }
        let first = element(app, "grid.folder.0")
        /// The menu's item (the header has a button of the same name).
        func item(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != 'grid.folders.all'", name)).firstMatch
        }
        first.press(forDuration: 1)
        XCTAssertTrue(item("Collapse All").waitForExistence(timeout: 5))
        shot(app, "folders-menu")
        item("Collapse All").tap()
        try waitFor(app, "all folded") { $0.sections == "Day 1:0,Day 2/Sunset:0,Day 10:0" }
        XCTAssertEqual(element(app, "grid.folders.all").label, "Expand All")
        first.press(forDuration: 1)
        XCTAssertTrue(item("Expand All").waitForExistence(timeout: 5))
        item("Expand All").tap()
        try waitFor(app, "all open again") { $0.folded == "" && $0.sections == "Day 1:30,Day 2/Sunset:8,Day 10:12" }
    }

    /// The tiles in view, from the top.
    @MainActor
    private func visibleTiles(_ app: XCUIApplication) -> [String] {
        let grid = element(app, "grid.scroll").frame
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'")).allElementsBoundByIndex
            .map { ($0.identifier, $0.frame) }
            .filter { $0.1.midY > grid.minY && $0.1.midY < grid.maxY }
            .sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }
            .map(\.0)
    }

    /// Partway down a grid with dividers, a pinch and a change of filter
    /// keep the photos that were at the top in view, and so does a divider.
    @MainActor
    func testPinchAndFilterKeepThePlace() throws {
        let app = launch("tree:long")
        try waitFor(app, "three folders") { $0.sections == "Day 1:150,Day 2/Sunset:80,Day 10:60" }
        element(app, "grid.filter").tap()
        XCTAssertTrue(element(app, "filter.kind.unrated").waitForExistence(timeout: 5))
        // To the second folder, through the page.
        element(app, "location.chip").tap()
        let row = element(app, "folderInfo.folder.1"), list = app.collectionViews.firstMatch
        for _ in 0 ..< 6 where !(row.exists && row.isHittable) { list.swipeUp() }
        row.tap()
        let divider = element(app, "grid.folder.1"), grid = element(app, "grid.scroll")
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let top = divider.frame.minY
        XCTAssertLessThan(top, grid.frame.minY + 60, "at the top")

        let columns = try XCTUnwrap(try read(app).gridColumns)
        grid.pinch(withScale: 2, velocity: 1)
        try waitFor(app, "bigger tiles") { ($0.gridColumns ?? 99) < columns }
        let fewer = try XCTUnwrap(try read(app).gridColumns)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(divider.frame.minY, top, accuracy: 8, "the divider stays at the top")
        shot(app, "folders-pinched")

        // On into its photos.
        grid.swipeUp(velocity: .slow)
        Thread.sleep(forTimeInterval: 1)
        let anchor = try XCTUnwrap(visibleTiles(app).first)
        XCTAssertTrue(anchor.hasPrefix("grid.tile.Sunset/"), anchor)
        XCTAssertNotEqual(anchor, "grid.tile.Sunset/DSC00001", "past the one the filter hides")
        // Only the unrated ones: all but its first photo.
        element(app, "filter.kind.unrated").tap()
        try waitFor(app, "all but one") { $0.shown == 289 }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(visibleTiles(app).contains(anchor), "\(anchor) in view with the filter: \(visibleTiles(app))")
        element(app, "filter.kind.unrated").tap()
        try waitFor(app, "all of them") { $0.shown == 290 }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(visibleTiles(app).contains(anchor), "\(anchor) in view without it: \(visibleTiles(app))")
        // Back to smaller tiles. On a tile: over the whole grid the fingers
        // start at the window's edges, on the Duo's column.
        let tiles = visibleTiles(app)
        element(app, tiles[tiles.count / 2]).pinch(withScale: 0.5, velocity: -1)
        try waitFor(app, "smaller tiles") { $0.gridColumns ?? 0 > fewer }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(visibleTiles(app).contains(anchor), "\(anchor) in view after the pinch: \(visibleTiles(app))")
        shot(app, "folders-pinched-back")
    }

    /// The viewer's filmstrip leaves a gap where the next folder begins.
    @MainActor
    func testTheFilmstripsGap() throws {
        let app = launch("tree")
        try waitFor(app, "three folders") { $0.photoCount == 50 }
        element(app, "grid.folder.0").tap()
        try waitFor(app, "Day 1 folded") { $0.folded == "Day 1" }
        element(app, "grid.tile.Sunset/DSC00001").tap()
        let strip = element(app, "viewer.filmstrip")
        XCTAssertTrue(strip.waitForExistence(timeout: 10))
        try waitFor(app, "the viewer") { $0.viewerStem == "Sunset/DSC00001" }
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "folders-filmstrip")
        // From the middle: half the photo (28.5 pt), then 4 + 2 + 10 pt, then
        // the last one of Day 1, 44.5 to 70.5 pt away. Without the gap it
        // would end at 60.5, and the tap would be on the one before it.
        strip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -66, dy: 0)).tap()
        try waitFor(app, "over the gap") { $0.viewerStem == "Day 1/DSC00030" }
    }
}
