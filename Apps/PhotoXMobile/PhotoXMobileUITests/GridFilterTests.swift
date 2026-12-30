import XCTest

/// The grid's filter button and bar, and the viewer following them. The
/// fixture: 24 dated photos with mixed scores (`-PhotoXFixtureScores
/// mixed`): by i % 6, 1: 5★, 2: rejected, 3 and 5: unrated, 4: 3★ Red,
/// 0: 1★ Green. 1–12 on 2026-12-05, 13–23 on 2026-12-06, 24 undated.
final class GridFilterTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait }
    }

    private struct Snapshot: Decodable {
        var shown: Int?
        var photoCount: Int?
        var filter: String?
        var filterBarOpen: Bool?
        var filterDays: String?
        var viewerStem: String?
        var viewerShownPosition: Int?
        var viewerIsShown: Bool?
        var lastViewed: String?
    }

    private let fixture = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24",
                           "-PhotoXFixtureDated", "YES", "-PhotoXFixtureScores", "mixed"]

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        return try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element.value as? String).utf8))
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
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// Every tile in the grid's accessibility tree (the lazy grid keeps
    /// the ones near the screen; the fixture fits).
    @MainActor
    private func tiles(_ app: XCUIApplication) -> Set<String> {
        Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'"))
            .allElementsBoundByIndex.map { String($0.identifier.dropFirst("grid.tile.DSC000".count)) })
    }

    /// Tiles on screen, top to bottom, left to right (numbers).
    @MainActor
    private func visibleTiles(_ app: XCUIApplication) -> [Int] {
        let scroll = element(app, "grid.scroll").frame
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'"))
            .allElementsBoundByIndex
            .map { ($0.identifier, $0.frame) }
            .filter { $0.1.midY > scroll.minY && $0.1.midY < scroll.maxY }
            .sorted { ($0.1.minY, $0.1.minX) < ($1.1.minY, $1.1.minX) }
            .compactMap { Int($0.0.dropFirst("grid.tile.DSC".count)) }
    }

    /// Closes the days list: a popover on iPad, a sheet on iPhone.
    @MainActor
    private func dismissList(_ app: XCUIApplication, _ row: XCUIElement) {
        let region = app.otherElements["PopoverDismissRegion"].firstMatch
        if region.exists {
            region.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "the list closed")
    }

    /// The filter button opens the bar; lit buttons show only their kinds
    /// (adding up within a group, narrowing between groups); the viewer's
    /// swipes skip the rest and its position counts only shown photos.
    @MainActor
    func testFilterBarAndTheViewerFollows() throws {
        let app = XCUIApplication()
        app.launchArguments = fixture
        app.launch()
        XCTAssertTrue(element(app, "grid.tile.DSC00001").waitForExistence(timeout: 20))
        let button = app.buttons["grid.filter"]
        // (An item in the Duo's column has no value: the bar and snapshot say it.)
        let ownButton = app.barColumn == nil
        if ownButton { XCTAssertEqual(button.value as? String, "off, bar closed") }
        XCTAssertFalse(element(app, "filter.bar").exists)
        XCTAssertFalse(element(app, "shoot.shown").exists, "no shown count without a filter")
        XCTAssertEqual(element(app, "shoot.stats").label, "24 photos, 12 rated, 4 rejected, 8 unrated")

        button.tap()
        let five = app.buttons["filter.kind.5"]
        XCTAssertTrue(five.waitForExistence(timeout: 5))
        XCTAssertEqual(five.value as? String, "4 photos")
        XCTAssertFalse(five.isSelected)
        XCTAssertFalse(app.buttons["filter.reset"].isEnabled)
        five.tap()
        app.buttons["filter.kind.3"].tap()
        XCTAssertTrue(five.isSelected)
        _ = try waitFor(app, "5★ and 3★") { $0.shown == 8 && $0.filter == "3,5" }
        XCTAssertEqual(element(app, "shoot.shown").label, "8 of 24 photos")
        if ownButton { XCTAssertEqual(button.value as? String, "on, bar open") }
        let expected: Set<String> = ["01", "04", "07", "10", "13", "16", "19", "22"]
        XCTAssertEqual(tiles(app), expected)
        screenshot(app, "filter-bar")

        // Red narrows it down to the red 3★ photos.
        app.buttons["filter.label.red"].tap()
        _ = try waitFor(app, "red 3★") { $0.shown == 4 && $0.filter == "3,5,label:red" }
        app.buttons["filter.label.red"].tap()
        _ = try waitFor(app, "back to 5★ and 3★") { $0.shown == 8 }

        // The bar hides; the filter stays (the button says so).
        button.tap()
        XCTAssertTrue(element(app, "filter.bar").waitForNonExistence(timeout: 5))
        if ownButton { XCTAssertEqual(button.value as? String, "on, bar closed") }
        XCTAssertEqual(try snapshot(app).shown, 8)

        element(app, "grid.tile.DSC00004").tap()
        let image = element(app, "viewer.image")
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        _ = try waitFor(app, "viewer on 4, 2nd of 8") { $0.viewerStem == "DSC00004" && $0.viewerShownPosition == 2 }
        XCTAssertEqual(element(app, "viewer.position").label, "2 / 8, filtered")
        image.swipeLeft()
        _ = try waitFor(app, "swipe skips 5 and 6") { $0.viewerStem == "DSC00007" && $0.viewerShownPosition == 3 }
        image.swipeRight()
        image.swipeRight()
        _ = try waitFor(app, "back to 1, skipping 2 and 3") { $0.viewerStem == "DSC00001" && $0.viewerShownPosition == 1 }
        screenshot(app, "filter-viewer")

        // "8 of 24 photos" opens the bar again; Reset brings everything back.
        app.buttons["viewer.close"].tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
        let shown = app.buttons["shoot.shown"]
        XCTAssertTrue(shown.waitForExistence(timeout: 5))
        shown.tap()
        let reset = app.buttons["filter.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        // At the bar's end: scrolled to on narrow screens.
        let window = app.windows.firstMatch.frame
        for _ in 0 ..< 3 where !window.contains(reset.frame) { element(app, "filter.bar").swipeLeft() }
        reset.tap()
        _ = try waitFor(app, "all shown") { $0.shown == 24 && $0.filter == "" }
        XCTAssertFalse(reset.isEnabled)
        if ownButton { XCTAssertEqual(button.value as? String, "off, bar open") }
    }

    /// The days list counts photos that pass the other filters; picking
    /// days shows "(n)" on the date button and only those days in the grid.
    @MainActor
    func testDaysListPicksDays() throws {
        let app = XCUIApplication()
        app.launchArguments = fixture + ["-PhotoXFilter", "5,3,1,rejected", "-PhotoXFilterBar", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "grid.tile.DSC00001").waitForExistence(timeout: 20))
        _ = try waitFor(app, "unrated not shown") { $0.shown == 16 && $0.filterBarOpen == true }
        let days = app.buttons["filter.days"]
        XCTAssertTrue(days.waitForExistence(timeout: 5))
        XCTAssertEqual(days.value as? String, "all days")
        days.tap()

        let first = app.buttons["days.2026-12-05"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        // Day 5: 12 photos, 4 unrated; day 6: 11, 4 unrated; one undated (1★).
        XCTAssertEqual(first.value as? String, "not picked, 8")
        XCTAssertEqual(app.buttons["days.2026-12-06"].value as? String, "not picked, 7")
        XCTAssertEqual(app.buttons["days.none"].value as? String, "not picked, 1")
        XCTAssertEqual(app.buttons["days.all"].value as? String, "picked, 16")
        app.buttons["days.2026-12-06"].tap()
        _ = try waitFor(app, "one day") { $0.filterDays == "2026-12-06" && $0.shown == 7 }
        app.buttons["days.none"].tap()
        _ = try waitFor(app, "two days") { $0.filterDays == "2026-12-06,none" && $0.shown == 8 }
        screenshot(app, "days-list")
        app.buttons["days.all"].tap()
        _ = try waitFor(app, "All Days clears the picks") { $0.filterDays == "" && $0.shown == 16 }
        first.tap()
        _ = try waitFor(app, "day 5") { $0.filterDays == "2026-12-05" && $0.shown == 8 }
        dismissList(app, first)

        XCTAssertEqual(days.value as? String, "1 day")
        XCTAssertTrue(tiles(app).allSatisfy { Int($0)! <= 12 }, "only day 5: \(tiles(app))")
        screenshot(app, "days-grid")
    }

    /// A photo scored out of the filter stays on screen (its position shows
    /// it's no longer counted); once you leave, it's skipped, and back in
    /// the grid it's gone.
    @MainActor
    func testScoringOutOfTheFilterInTheViewer() throws {
        let app = XCUIApplication()
        // Only Red: 4 10 16 22. A Label tap (Green by default) stays on the photo.
        app.launchArguments = fixture + ["-PhotoXFilter", "label:red"]
        app.launch()
        let tile = element(app, "grid.tile.DSC00010")
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        _ = try waitFor(app, "only red") { $0.shown == 4 }
        tile.tap()
        let image = element(app, "viewer.image")
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        _ = try waitFor(app, "on 10") { $0.viewerStem == "DSC00010" && $0.viewerShownPosition == 2 }

        app.buttons["rating.label"].tap()
        let labelled = try waitFor(app, "green now, still here, not counted") {
            $0.viewerStem == "DSC00010" && $0.viewerIsShown == false && $0.shown == 3
        }
        XCTAssertEqual(labelled.viewerShownPosition, 1, "after the one before it")
        XCTAssertEqual(element(app, "viewer.position").label, "1 / 3, not in the filter")
        screenshot(app, "scored-out-of-filter")

        image.swipeLeft()
        _ = try waitFor(app, "on to 16") { $0.viewerStem == "DSC00016" }
        image.swipeRight()
        _ = try waitFor(app, "back skips 10") { $0.viewerStem == "DSC00004" }
        app.buttons["viewer.close"].tap()
        XCTAssertTrue(element(app, "grid.tile.DSC00004").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "grid.tile.DSC00010").exists, "10 left the grid")
    }

    /// A filter that matches nothing says so and offers Reset.
    @MainActor
    func testNothingMatches() throws {
        let app = XCUIApplication()
        app.launchArguments = fixture + ["-PhotoXFilter", "4"]
        app.launch()
        let empty = element(app, "grid.empty")
        XCTAssertTrue(empty.waitForExistence(timeout: 20))
        XCTAssertEqual(element(app, "shoot.shown").label, "0 of 24 photos")
        screenshot(app, "nothing-matches")
        let reset = app.buttons["grid.empty.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        // Under a full run's load a tap here has been dropped (the filter
        // still on 10 s later): once more if the grid didn't take it.
        let end = Date().addingTimeInterval(5)
        while try snapshot(app).filter != "", Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        if try snapshot(app).filter != "" {
            // What the screen holds when the tap didn't take (the Duo has
            // lost the button after one: something else got it).
            let snapshots = app.descendants(matching: .any).matching(identifier: "test.snapshot").allElementsBoundByIndex
            let raw = snapshots.map { "\($0.frame) \($0.value as? String ?? "-")" }.joined(separator: "\n")
            let tree = XCTAttachment(string: "reset \(reset.exists ? "\(reset.frame) hittable \(reset.isHittable)" : "gone")\nsnapshots \(snapshots.count):\n\(raw)\n\(app.debugDescription)")
            tree.name = "reset-not-taken"
            tree.lifetime = .keepAlways
            add(tree)
            if reset.exists { reset.tap() }
        }
        _ = try waitFor(app, "everything back") { $0.shown == 24 && $0.filter == "" }
        XCTAssertTrue(empty.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "grid.tile.DSC00001").exists)
    }

    /// Rows of tiles fully below the grid's top edge, once scrolling has
    /// settled (two equal reads).
    @MainActor
    private func settledRows(_ app: XCUIApplication) -> [[Int]] {
        func rows() -> [[Int]] {
            let scroll = element(app, "grid.scroll").frame
            let tiles = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'"))
                .allElementsBoundByIndex
                .map { ($0.identifier, $0.frame) }
                .filter { $0.1.minY >= scroll.minY - 2 && $0.1.midY < scroll.maxY }
            let byRow = Dictionary(grouping: tiles) { Int($0.1.minY.rounded()) }
            return byRow.keys.sorted().map { y in
                byRow[y]!.sorted { $0.1.minX < $1.1.minX }.compactMap { Int($0.0.dropFirst("grid.tile.DSC".count)) }
            }
        }
        var last = rows()
        for _ in 0 ..< 20 {
            Thread.sleep(forTimeInterval: 0.25)
            let now = rows()
            if now == last, !now.isEmpty { return now }
            last = now
        }
        return last
    }

    /// Lighting a filter deep in a long shoot keeps the place: the top
    /// row's first photo if it's still shown, else the next shown one; and
    /// Reset keeps that photo at the top.
    @MainActor
    func testChangingTheFilterKeepsThePlace() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:1200", "-PhotoXFixtureDated", "YES",
                               "-PhotoXFixtureScores", "mixed", "-PhotoXFilterBar", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "grid.tile.DSC00001").waitForExistence(timeout: 60))
        let scroll = element(app, "grid.scroll")
        for _ in 0 ..< 10 { scroll.swipeUp() }
        let before = settledRows(app)
        let top = try XCTUnwrap(before.first?.first, "a tile in view")
        XCTAssertGreaterThan(top, 150, "deep in the shoot")
        // The first 5★ photo (i % 6 == 1) at or after the top row's first.
        let keep = (top ... top + 5).first { $0 % 6 == 1 }!
        app.buttons["filter.kind.5"].tap()
        _ = try waitFor(app, "only 5★") { $0.shown == 200 }
        let after = settledRows(app)
        screenshot(app, "filter-kept-place")
        // The top row can sit partly under the grid's edge: the first two.
        XCTAssertTrue(after.prefix(2).joined().contains(keep), "\(keep) at the top after filtering from \(top): \(after)")
        XCTAssertTrue(after.joined().allSatisfy { $0 % 6 == 1 }, "only 5★ tiles: \(after)")

        // Reset: the filtered top row's first photo stays in the top row.
        let filteredTop = try XCTUnwrap(after.first?.first)
        let reset = app.buttons["filter.reset"]
        let window = app.windows.firstMatch.frame
        for _ in 0 ..< 3 where !window.contains(reset.frame) { element(app, "filter.bar").swipeLeft() }
        reset.tap()
        _ = try waitFor(app, "all back") { $0.shown == 1200 }
        let back = settledRows(app)
        XCTAssertTrue(back.prefix(2).joined().contains(filteredTop), "\(filteredTop) at the top after Reset: \(back)")
    }
}
