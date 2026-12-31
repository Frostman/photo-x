import XCTest

/// Labs: from the start screen's version on a folder chosen just for Labs, and from
/// Settings inside a shoot. Checks the model (test snapshot) and the screen.
final class LabsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var labsRuns: Int
        var labsOpens: Int
        var labsRunning: Bool
        var labsLastIndexed: Int?
        var labsLastLoads: Int?
        var labsLastRAWLoads: Int?
        var labsLastError: String?
        var cardTestState: String
        var cardTestSent: Int
        var cardTestUnrestored: Int?
    }

    private var sample: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample")
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// Labs from the start screen: the version, then Labs.
    @MainActor
    private func openLabs(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
    }

    /// Scrolls the Labs form until `id` is on screen: a Form only builds
    /// rows near the visible part, and on iPads Labs is a smaller sheet.
    @MainActor @discardableResult
    private func reveal(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let e = element(app, id)
        let form = app.collectionViews.firstMatch
        // Clear of the see-through navigation bar too: a row under it
        // counts as hittable, but the bar takes the tap.
        // (Frames, not isHittable: asking that of an off-screen row can fail
        // the test instead of answering no.)
        func clear() -> Bool {
            guard e.exists else { return false }
            let f = e.frame, visible = form.frame
            return !f.isEmpty && f.minY >= app.navigationBars.firstMatch.frame.maxY && f.maxY <= visible.maxY
        }
        for direction in [0, 1] {
            for _ in 0 ..< 10 {
                if clear() { return e }
                if direction == 0 { form.swipeUp() } else { form.swipeDown() }
            }
        }
        XCTAssertTrue(e.waitForExistence(timeout: 2), "\(id) never came on screen")
        return e
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    /// Waits until a benchmark started from `runsBefore` results has finished.
    @MainActor
    private func waitForRun(_ app: XCUIApplication, after runsBefore: Int, timeout: TimeInterval) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let s = try snapshot(app)
            if !s.labsRunning, s.labsRuns > runsBefore { return s }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("benchmark didn't finish in \(Int(timeout)) s")
        return try snapshot(app)
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        for (i, screen) in XCUIScreen.screens.enumerated() {
            let shot = XCTAttachment(screenshot: screen.screenshot())
            shot.name = "labs-\(name)-\(device)-screen\(i)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    @MainActor
    func testLabsFromStartScreenBenchmarksAFolderWithoutOpeningIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXLabsFolder", "synthetic:30"]
        app.launch()
        openLabs(app)

        let folder = reveal(app, "labs.folder")
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertTrue(folder.label.contains("PhotoXFixture-labs"), folder.label)
        XCTAssertTrue(reveal(app, "labs.chooseFolder").exists, "the start screen's Labs can pick a folder")
        let before = try snapshot(app)

        reveal(app, "labs.run").tap()
        let after = try waitForRun(app, after: before.labsRuns, timeout: 60)
        XCTAssertEqual(after.labsRuns, before.labsRuns + 1)
        XCTAssertEqual(after.labsLastIndexed, 30)
        XCTAssertNil(after.labsLastError)
        XCTAssertEqual(after.screen, "start", "Labs never opens the folder as a shoot")
        XCTAssertEqual(after.labsOpens, before.labsOpens, "a benchmark isn't a folder open")
        XCTAssertTrue(reveal(app, "labs.run").waitForExistence(timeout: 5))

        let newest = reveal(app, "labs.result.0")
        XCTAssertTrue(newest.label.contains("Benchmark"), newest.label)
        reveal(app, "labs.share")
        screenshot(app, "start-after-run")

        reveal(app, "labs.result.0").tap()
        let text = element(app, "labs.resultText")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(text.label.contains("30 of 30 photos"), text.label)
        XCTAssertTrue(text.label.contains("Indexing 30 photos again"), text.label)
        XCTAssertTrue(text.label.contains("4 at a time (the app's setting)"), text.label)
        XCTAssertFalse(text.label.contains("PhotoXFixture"), "names stay out unless included")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        reveal(app, "labs.check").tap()
        let check = reveal(app, "labs.checkResult")
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertTrue(check.label.contains("PhotoXFixture-labs"), check.label)

        // The synthetic shoot: 30 ARW + JPG pairs, every file listed every time.
        reveal(app, "labs.listing").tap()
        let listing = element(app, "labs.listingResult")
        XCTAssertTrue(listing.waitForExistence(timeout: 10))
        // Read where it is: on a short screen the whole text can't sit clear of the bar.
        let listed = listing.label
        XCTAssertTrue(listed.contains("ARW without HIF/JPG: 0"), listed)
        XCTAssertTrue(listed.contains("The listings agree."), listed)

        element(app, "labs.done").tap()
        XCTAssertTrue(element(app, "start.openFolder").waitForExistence(timeout: 5))
    }

    @MainActor
    func testOpeningAFolderRecordsItsTimeAndSettingsLabsUsesTheShoot() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:40"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        XCTAssertGreaterThanOrEqual(try snapshot(app).labsOpens, 1)

        element(app, "grid.settings").tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        reveal(app, "settings.labs").tap()
        let folder = element(app, "labs.folder")
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertTrue(folder.label.contains("PhotoXFixture-synthetic"), folder.label)
        XCTAssertFalse(element(app, "labs.chooseFolder").exists, "inside a shoot, Labs uses the shoot")
        let newest = reveal(app, "labs.result.0")
        XCTAssertTrue(newest.label.contains("Folder open"), newest.label)
        XCTAssertTrue(newest.label.contains("40 photos"), newest.label)
        screenshot(app, "settings")
    }

    /// The card check: a card read twice under one name, then under another.
    @MainActor
    func testReadingACard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXLabsFolder", "card"]
        app.launch()
        openLabs(app)
        XCTAssertTrue(reveal(app, "labs.folder").label.contains("PhotoXFixture-labs-card"))
        let label = reveal(app, "labs.card.label")
        label.tap()
        label.typeText("A\n")
        reveal(app, "labs.card.read").tap()
        XCTAssertTrue(reveal(app, "labs.card.0").label.contains("A"))
        XCTAssertEqual(element(app, "labs.card.summary").label, "First card read.")
        reveal(app, "labs.card.read").tap()
        XCTAssertTrue(reveal(app, "labs.card.1").exists)
        let summary = reveal(app, "labs.card.summary").label
        XCTAssertTrue(summary.contains("Against “A” of ") && summary.contains("Same: ") && !summary.contains("Changed: "), summary)
        screenshot(app, "card-check")
        reveal(app, "labs.card.0").tap()
        XCTAssertTrue(element(app, "labs.card.compared").waitForExistence(timeout: 5))
        screenshot(app, "card-reading")
    }

    /// Dangerous: the card test changes the ratings of photos that have a
    /// sidecar, stops, and puts every rating back. Debug builds show it.
    @MainActor
    func testCardTestChangesRatingsAndRestoresThem() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12", "-PhotoXFixtureSidecars", "4"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        element(app, "grid.settings").tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        reveal(app, "settings.labs").tap()

        reveal(app, "labs.cardTest.start").tap()
        let confirm = app.buttons.matching(identifier: "labs.cardTest.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let deadline = Date().addingTimeInterval(20)
        var s = try snapshot(app)
        while s.cardTestSent < 6, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            s = try snapshot(app)
        }
        XCTAssertEqual(s.cardTestState, "running")
        XCTAssertGreaterThanOrEqual(s.cardTestSent, 6)
        XCTAssertEqual(s.cardTestUnrestored, 4)
        screenshot(app, "card-test-running")
        reveal(app, "labs.cardTest.stop").tap()

        reveal(app, "labs.cardTest.restore").tap()
        let restoreDeadline = Date().addingTimeInterval(20)
        s = try snapshot(app)
        while s.cardTestState != "restored", Date() < restoreDeadline {
            Thread.sleep(forTimeInterval: 0.3)
            s = try snapshot(app)
        }
        XCTAssertEqual(s.cardTestState, "restored")
        XCTAssertNil(s.cardTestUnrestored)
        let status = reveal(app, "labs.cardTest.status")
        XCTAssertTrue(status.label.contains("All 4 ratings are back"), status.label)
        screenshot(app, "card-test-restored")
    }

    /// The real sample shoot: photos load as the viewer loads them.
    @MainActor
    func testBenchmarkOnTheSampleShootLoadsPhotos() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXLabsFolder", sample.path]
        app.launch()
        openLabs(app)
        XCTAssertTrue(reveal(app, "labs.run").waitForExistence(timeout: 5))
        let before = try snapshot(app)
        reveal(app, "labs.run").tap()
        let after = try waitForRun(app, after: before.labsRuns, timeout: 240)
        XCTAssertNil(after.labsLastError)
        XCTAssertGreaterThan(after.labsLastIndexed ?? 0, 10)
        XCTAssertEqual(after.labsLastLoads, 8)
        XCTAssertEqual(after.labsLastRAWLoads, 5)

        reveal(app, "labs.result.0").tap()
        let text = element(app, "labs.resultText")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue(text.label.contains("screen size"), text.label)
        XCTAssertFalse(text.label.contains("failed:"), text.label)
        XCTAssertTrue(text.label.contains("MB/s"), text.label)
        XCTAssertTrue(text.label.contains("of which reading the file"), text.label)
        XCTAssertTrue(text.label.contains("of which decoding at screen size"), text.label)
        XCTAssertTrue(text.label.contains("16 at a time"), text.label)
        // RAW through the viewer's own path; the sample is all A1 II.
        XCTAssertTrue(text.label.contains("RAW (Show RAW, decoded by Core Image):"), text.label)
        XCTAssertTrue(text.label.contains("of which decoding at full size"), text.label)
        XCTAssertTrue(text.label.contains("app memory: "), text.label)
        XCTAssertTrue(text.label.contains("with a full-size RAW held"), text.label)
        XCTAssertTrue(text.label.contains("after clearing Core Image's caches"), text.label)
        XCTAssertTrue(text.label.contains("Details histogram"), text.label)
        XCTAssertFalse(text.label.contains("camera not supported"), text.label)
        screenshot(app, "sample-result")
    }
}
