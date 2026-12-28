import XCTest

/// Labs → Open Videos, on small clips the app makes for the test: the entry,
/// the grid and the viewer.
final class VideoTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var photoCount: Int?
        var clipCount: Int?
        var viewerStem: String?
        var viewerIsClip: Bool?
        var detailsOpen: Bool?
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
        XCTAssertLessThan(open.frame.minY, element(app, "labs.chooseFolder").frame.minY)
        shot(app, "videos-labs")
        open.tap()
        // The system's folder picker, over Labs.
        XCTAssertTrue(app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].waitForExistence(timeout: 10)
            || app.buttons["Cancel"].waitForExistence(timeout: 5), "no folder picker")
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
}
