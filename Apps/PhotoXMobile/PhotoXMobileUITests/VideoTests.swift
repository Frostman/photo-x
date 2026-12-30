import XCTest

/// Videos, on small clips the app makes for the test: beside photos,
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
        // Long enough for the app to make its clips first on a busy Mac.
        let start = Date()
        while Date().timeIntervalSince(start) < 90 {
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

    /// Settings has the videos' own switch, on at first.
    @MainActor
    func testSettingsHaveTheAutoplaySwitch() throws {
        let app = launch("videos:m4root:1")
        XCTAssertTrue(element(app, "grid.settings").waitForExistence(timeout: 30))
        element(app, "grid.settings").tap()
        let toggle = app.switches["settings.autoplayClips"].firstMatch
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 6 where !(toggle.exists && toggle.isHittable) { list.swipeUp(velocity: .slow) }
        XCTAssertEqual(toggle.value as? String, "1")
        shot(app, "videos-settings")
    }

    /// A card with both: in the order they were taken, one filter for each,
    /// and the viewer goes from a photo to a video.
    @MainActor
    func testACardWithPhotosAndVideos() throws {
        let app = launch("card:videos")
        _ = try snapshot(app) { $0.photoCount == 6 && $0.clipCount == 2 }
        XCTAssertEqual(element(app, "shoot.stats").label, "4 photos · 2 videos, 0 rated, 0 rejected, 6 unrated")
        let photo = element(app, "grid.tile.100/DSC00001"), clip = element(app, "grid.tile.C0001"), next = element(app, "grid.tile.100/DSC00002")
        XCTAssertTrue(clip.waitForExistence(timeout: 5))
        func isBefore(_ a: XCUIElement, _ b: XCUIElement) -> Bool { a.frame.minY < b.frame.minY - 1 || abs(a.frame.minY - b.frame.minY) <= 1 && a.frame.minX < b.frame.minX }
        XCTAssertTrue(isBefore(photo, clip) && isBefore(clip, next), "\(photo.frame) \(clip.frame) \(next.frame)")
        shot(app, "mixed-grid")
        photo.tap()
        let image = element(app, "viewer.image")
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        image.swipeLeft()
        _ = try snapshot(app) { $0.viewerStem == "C0001" && $0.viewerIsClip == true }
        shot(app, "mixed-viewer")
        app.buttons["viewer.close"].firstMatch.tap()
        XCTAssertTrue(element(app, "grid.filter").waitForExistence(timeout: 5))
        element(app, "grid.filter").tap()
        let videos = element(app, "filter.media.video")
        XCTAssertTrue(videos.waitForExistence(timeout: 5))
        // Photos and Videos come first, then the days and the folders.
        let order = ["filter.media.photo", "filter.media.video", "filter.days", "filter.folders"].map { element(app, $0).frame.minX }
        XCTAssertEqual(order, order.sorted(), "\(order)")
        videos.tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 5))
        XCTAssertEqual(element(app, "shoot.shown").label, "0 of 4 photos, 2 of 2 videos")
        XCTAssertTrue(clip.exists)
        shot(app, "mixed-filter")
    }

    /// A folder with both: its divider counts each, also what a filter shows.
    @MainActor
    func testADividerCountsPhotosAndVideos() throws {
        let app = launch("tree:videos")
        _ = try snapshot(app) { $0.photoCount == 6 }
        let divider = element(app, "grid.folder.0")
        XCTAssertTrue(divider.waitForExistence(timeout: 5))
        XCTAssertEqual(divider.label, "Card, 4 photos · 2 videos")
        shot(app, "divider-both")
        element(app, "grid.filter").tap()
        let photos = element(app, "filter.media.photo")
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        photos.tap()
        let filtered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Card, 4 of 4 photos, 0 of 2 videos'"), object: divider)
        XCTAssertEqual(XCTWaiter.wait(for: [filtered], timeout: 5), .completed, divider.label)
        shot(app, "divider-filtered")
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
        XCTAssertEqual(element(app, "shoot.stats").label, "3 videos, 0 rated, 0 rejected, 3 unrated")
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

    /// Export copies every file of each clip, and calls them videos.
    @MainActor
    func testExportCopiesEveryFileOfAClip() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "videos:m4root:3", "-PhotoXExportTarget", "empty"]
        app.launch()
        let export = element(app, "grid.export")
        // The app makes the clips first: slow on a busy Mac.
        XCTAssertTrue(export.waitForExistence(timeout: 90))
        export.tap()
        // Three clips, each with its thumbnail and XML, one with a proxy.
        _ = try snapshot(app) { $0.exportFiles == 10 }
        XCTAssertTrue(element(app, "export.photos").label.contains("videos"), element(app, "export.photos").label)
        XCTAssertTrue(element(app, "export.clipFiles").exists)
        XCTAssertFalse(element(app, "export.kind").exists, "no RAW or HIF/JPG to choose")
        XCTAssertFalse(element(app, "export.destination").exists, "Photos takes no videos")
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
