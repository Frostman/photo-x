import XCTest

/// Labs → Open Videos, on small clips the app makes for the test: the entry,
/// the grid and the viewer.
final class VideoTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var photoCount: Int?
        var clipCount: Int?
        var rated: Int?
        var rejected: Int?
        var unsaved: Int?
        var viewerStem: String?
        var viewerIsClip: Bool?
        var detailsOpen: Bool?
        var clipPlaying: Bool?
        var clipPosition: Double?
        var clipShowsFull: Bool?
        var clipSound: Bool?
        var clipFocus: Bool?
        var exportFiles: Int?
        var exportState: String?
        var exportCopied: Int?
        var exportChecked: Int?
        var exportAllThere: Bool?
    }

    @MainActor
    private func launch(_ fixture: String? = "videos:m4root:3") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"] + (fixture.map { ["-PhotoXFixture", $0] } ?? [])
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func snapshot(_ app: XCUIApplication, until done: (Snapshot) -> Bool) throws -> Snapshot {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        var last: Snapshot?
        for _ in 0 ..< 60 {
            let now = try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(element.value as? String).utf8))
            if done(now) { return now }
            last = now
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("never got there: \(String(describing: last))")
        return try XCTUnwrap(last)
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The first row of the first section, on the start screen's Labs.
    @MainActor
    func testLabsOffersVideosFirst() throws {
        let app = launch(nil)
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        let open = element(app, "labs.openVideos")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertLessThan(open.frame.minY, element(app, "labs.autoplayClips").frame.minY)
        shot(app, "videos-labs")
        open.tap()
        // The system's folder picker, over Labs.
        let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10) || app.buttons["Cancel"].waitForExistence(timeout: 5), "no folder picker")
        // Labs' own folder still has its picker too.
        app.buttons["Cancel"].firstMatch.tap()
        let choose = element(app, "labs.chooseFolder")
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 5))
        for _ in 0 ..< 4 where !(choose.exists && choose.isHittable) { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        choose.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 10) || app.buttons["Cancel"].waitForExistence(timeout: 5), "no picker for Labs' folder")
    }

    /// The other way in: the Servers sheet, to choose a folder of videos.
    @MainActor
    func testLabsOffersVideosOnAServer() throws {
        let app = launch(nil)
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        let open = element(app, "labs.openServerVideos")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(open.frame.minY, element(app, "labs.openVideos").frame.minY)
        open.tap()
        XCTAssertTrue(app.navigationBars["Videos on a Server"].waitForExistence(timeout: 5))
        shot(app, "videos-servers")
    }

    /// The rating buttons work as on photos: saved, then on to the next clip.
    @MainActor
    func testRatingAClipSavesAndMovesOn() throws {
        let app = launch()
        let tile = element(app, "grid.tile.C0002")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        _ = try snapshot(app) { $0.viewerStem == "C0002" && $0.clipPlaying == true }
        element(app, "rating.star").tap()
        _ = try snapshot(app) { $0.viewerStem == "C0003" && $0.rated == 1 && $0.unsaved == 0 }
        element(app, "rating.reject").tap()
        _ = try snapshot(app) { $0.rejected == 1 && $0.unsaved == 0 }
        XCTAssertTrue(element(app, "score.pill").label.localizedCaseInsensitiveContains("reject"), element(app, "score.pill").label)
        shot(app, "videos-rated")
        XCTAssertFalse(element(app, "rating.blockedReason").exists)
    }

    @MainActor
    func testTheGridShowsLengthsAndTheViewerAClip() throws {
        let app = launch()
        let now = try snapshot(app) { $0.screen == "shoot" }
        XCTAssertEqual(now.photoCount, 3)
        XCTAssertEqual(now.clipCount, 3)
        XCTAssertEqual(element(app, "shoot.stats").label, "3 clips · 0:06, 0 rated, 0 rejected, 3 unrated")
        let tile = element(app, "grid.tile.C0002")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertEqual(tile.label, "C0002, video 0:02")
        shot(app, "videos-grid")
        tile.tap()
        let viewer = try snapshot(app) { $0.viewerStem == "C0002" }
        XCTAssertEqual(viewer.viewerIsClip, true)
        XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "viewer.info").label.hasPrefix("C0002 · "))
        if app.keyboards.count == 0 { element(app, "viewer.details").tap() }
        _ = try snapshot(app) { $0.detailsOpen == true }
        XCTAssertTrue(element(app, "details.videoFormat").waitForExistence(timeout: 5))
        shot(app, "videos-viewer")
    }

    /// The bar: pause, a frame on, scrub, sound, the RAW switch, and a tap on
    /// the picture hides it.
    @MainActor
    func testPlaysAndTheBarControlsIt() throws {
        let app = launch("videos:m4root:6")
        let tile = element(app, "grid.tile.C0006")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        _ = try snapshot(app) { $0.clipPlaying == true && ($0.clipPosition ?? 0) > 0.3 }
        XCTAssertTrue(element(app, "viewer.info").label.hasPrefix("C0006 · Proxy"))
        let play = element(app, "viewer.play")
        shot(app, "videos-playing")
        play.tap()
        let paused = try snapshot(app) { $0.clipPlaying == false }
        XCTAssertTrue(element(app, "viewer.time").waitForExistence(timeout: 5))
        shot(app, "videos-paused")
        element(app, "viewer.frameForward").tap()
        _ = try snapshot(app) { ($0.clipPosition ?? 0) > (paused.clipPosition ?? 0) + 0.01 }
        let bar = element(app, "viewer.scrubber")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        let scrubbed = try snapshot(app) { abs(($0.clipPosition ?? 0) - (paused.clipPosition ?? 0)) > 1 }
        XCTAssertEqual(scrubbed.viewerStem, "C0006", "a drag on the bar never changes the clip")
        XCTAssertEqual(scrubbed.clipPlaying, false)
        element(app, "viewer.sound").tap()
        _ = try snapshot(app) { $0.clipSound == true }
        element(app, "viewer.sound").tap()
        element(app, "viewer.details").tap()
        XCTAssertTrue(element(app, "details.rawToggle").waitForExistence(timeout: 5))
        element(app, "details.rawToggle").tap()
        _ = try snapshot(app) { $0.clipShowsFull == true }
        XCTAssertTrue(element(app, "viewer.info").label.hasPrefix("C0006 · MP4"))
        element(app, "viewer.details").tap()
        _ = try snapshot(app) { $0.detailsOpen == false }
        element(app, "viewer.image").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(play.waitForNonExistence(timeout: 5), "a tap hides the bar")
        element(app, "viewer.image").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5), "and shows it again")
        // Swipes still go to the next clip and it starts.
        element(app, "viewer.image").swipeRight()
        _ = try snapshot(app) { $0.viewerStem == "C0005" && $0.clipPlaying == true }
    }

    /// The camera's focus frame over a real clip (read-only), at three
    /// places, and off with the AF overlay.
    @MainActor
    func testTheFocusFrameShowsOnARealClip() throws {
        let clips = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "sample/M4ROOT")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: clips.appending(path: "CLIP/C0026.MP4").path), "needs the local sample/ clips")
        let app = launch(clips.path)
        let tile = element(app, "grid.tile.C0026")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        _ = try snapshot(app) { $0.viewerStem == "C0026" && $0.clipPlaying == true && $0.clipFocus == true }
        element(app, "viewer.play").tap()
        let bar = element(app, "viewer.scrubber")
        var at = 0.1
        for (n, place) in [0.3, 0.6, 0.9].enumerated() {
            bar.coordinate(withNormalizedOffset: CGVector(dx: at, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: place, dy: 0.5)))
            at = place
            _ = try snapshot(app) { $0.clipPlaying == false && $0.clipFocus == true }
            Thread.sleep(forTimeInterval: 0.5)   // the picture there, for the screenshot
            shot(app, "videos-focus-\(n)")
        }
        element(app, "viewer.details").tap()
        XCTAssertTrue(element(app, "details.afToggle").waitForExistence(timeout: 5))
        element(app, "details.afToggle").tap()
        _ = try snapshot(app) { $0.clipFocus == false }
        element(app, "details.afToggle").tap()
        _ = try snapshot(app) { $0.clipFocus == true }
    }

    /// Export copies every file of each clip, and says so in clips.
    @MainActor
    func testExportCopiesEveryFileOfAClip() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "videos:m4root:3", "-PhotoXExportTarget", "empty"]
        app.launch()
        let export = element(app, "grid.export")
        XCTAssertTrue(export.waitForExistence(timeout: 30))
        export.tap()
        // Three clips, each with its thumbnail and XML, one with a proxy.
        _ = try snapshot(app) { $0.exportFiles == 10 }
        XCTAssertTrue(element(app, "export.photos").label.contains("clips"), element(app, "export.photos").label)
        XCTAssertTrue(element(app, "export.clipFiles").exists)
        XCTAssertFalse(element(app, "export.kind").exists, "no RAW or HIF/JPG to choose")
        XCTAssertFalse(element(app, "export.destination").exists, "Photos takes no clips")
        shot(app, "videos-export")
        let start = element(app, "export.start")
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        for _ in 0 ..< 40 where !start.isEnabled { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertTrue(start.label.contains("10 files"), start.label)
        start.tap()
        _ = try snapshot(app) { $0.exportState == "done" && $0.exportCopied == 10 && $0.exportChecked == 10 }
        XCTAssertTrue(element(app, "export.result").label.contains("10 files exported"), element(app, "export.result").label)
        shot(app, "videos-exported")
        element(app, "export.done").tap()
        XCTAssertTrue(export.waitForExistence(timeout: 5))
    }
}
