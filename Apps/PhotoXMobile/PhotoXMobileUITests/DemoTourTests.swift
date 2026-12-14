import XCTest

/// The guided tour's first chapter, done with the real gestures: each step
/// advances on the app's own state (test snapshot) and its hint is on
/// screen, the hand on its target.
final class DemoTourTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var demo: Bool?
        var demoStep: String?
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = element(app, "test.snapshot")
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor @discardableResult
    private func waitFor(_ app: XCUIApplication, step: String?, timeout: TimeInterval = 15) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let s = try snapshot(app)
            if s.demoStep == step { return s }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let s = try snapshot(app)
        XCTFail("tour step \(step ?? "none") not reached: \(s)")
        return s
    }

    @MainActor
    private func hint(_ app: XCUIApplication) -> String {
        let hint = element(app, "demo.hint")
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "no hint on screen")
        return hint.label
    }

    @MainActor
    func testChapterOneByTapSwipeAndDoubleTap() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "demo", "-PhotoXDemoTour", "YES", "-PhotoXStillHints", "YES"]
        app.launch()
        try waitFor(app, step: "1.1", timeout: 90)

        // 1.1: the hand on the first photo.
        XCTAssertTrue(hint(app).contains("Tap a photo"), hint(app))
        let tile = element(app, "grid.tile.DSC00101")
        let hand = element(app, "demo.hand")
        XCTAssertTrue(hand.exists && tile.frame.contains(CGPoint(x: hand.frame.midX, y: hand.frame.midY)),
                      "hand \(hand.frame) on the tile \(tile.frame)")
        XCTAssertTrue(element(app, "demo.bar").exists)
        tile.tap()

        // 1.2: swipe left.
        try waitFor(app, step: "1.2")
        XCTAssertTrue(hint(app).contains("Swipe left"), hint(app))
        let photo = element(app, "viewer.image")
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        photo.swipeLeft()

        // 1.3: double-tap to 100%.
        try waitFor(app, step: "1.3")
        XCTAssertTrue(hint(app).contains("Double-tap"), hint(app))
        element(app, "viewer.image").doubleTap()

        // The chapter's end card; Done ends the tour, the demo stays open.
        try waitFor(app, step: "done:1")
        XCTAssertTrue(element(app, "demo.chapterDone").exists)
        element(app, "demo.done").tap()
        let after = try waitFor(app, step: nil)
        XCTAssertEqual(after.demo, true, "the demo shoot stays open after the tour")
        XCTAssertFalse(element(app, "demo.bar").exists)
    }

    @MainActor
    func testStopEndsTheTourAndKeepsTheDemo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "demo", "-PhotoXDemoTour", "YES", "-PhotoXStillHints", "YES"]
        app.launch()
        try waitFor(app, step: "1.1", timeout: 90)
        element(app, "demo.stop").tap()
        let after = try waitFor(app, step: nil)
        XCTAssertEqual(after.screen, "shoot")
        XCTAssertEqual(after.demo, true)
        XCTAssertFalse(element(app, "demo.hint").exists)
    }
}
