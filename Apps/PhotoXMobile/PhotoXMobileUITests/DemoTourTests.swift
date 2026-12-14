import XCTest

/// The guided tour's chapters, done with the real gestures: each step
/// advances on the app's own state (test snapshot) and its hint is on
/// screen, the hand on its target.
final class DemoTourTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var demo: Bool?
        var demoStep: String?
        var showAFOverlay: Bool?
        var detailsOpen: Bool?
        var showFilmstrip: Bool?
        var viewerStem: String?
    }

    /// Your filmstrip is off; the tour's own settings have it on.
    private static let launch = ["-PhotoXUITest", "YES", "-PhotoXFixture", "demo", "-PhotoXDemoTour", "YES",
                                 "-PhotoXStillHints", "YES", "-showFilmstrip", "NO"]

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = element(app, "test.snapshot").firstMatch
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
    private func handIsOn(_ app: XCUIApplication, _ id: String) -> Bool {
        let hand = element(app, "demo.hand")
        let target = element(app, id)
        return hand.exists && target.exists && target.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: hand.frame.midX, y: hand.frame.midY))
    }

    @MainActor
    func testChaptersOneAndTwoByRealGestures() throws {
        let app = XCUIApplication()
        app.launchArguments = Self.launch
        app.launch()
        try chaptersOneAndTwo(app)

        // Done ends the tour, the demo stays open, your settings back.
        element(app, "demo.done").tap()
        let after = try waitFor(app, step: nil)
        XCTAssertEqual(after.demo, true, "the demo shoot stays open after the tour")
        XCTAssertEqual(after.showFilmstrip, false, "your settings back after the tour")
        XCTAssertFalse(element(app, "demo.bar").exists)
    }

    @MainActor
    func testChaptersThreeToFiveAndTheEnd() throws {
        let app = XCUIApplication()
        app.launchArguments = Self.launch
        app.launch()
        try chaptersOneAndTwo(app)
        element(app, "demo.nextChapter").tap()

        // 3.1: tap ★ (the tour stays on the photo after a rating).
        try waitFor(app, step: "3.1")
        XCTAssertTrue(handIsOn(app, "rating.star"), "hand on ★")
        element(app, "rating.star").tap()

        // 3.2: hold ★, pick five.
        try waitFor(app, step: "3.2")
        XCTAssertTrue(hint(app).contains("Hold ★"), hint(app))
        element(app, "rating.star").press(forDuration: 1.0)
        let five = app.buttons["★★★★★"]
        XCTAssertTrue(five.waitForExistence(timeout: 5), "★'s list opens")
        five.tap()

        // 3.3: tap ✕.
        try waitFor(app, step: "3.3")
        XCTAssertTrue(handIsOn(app, "rating.reject"), "hand on ✕")
        element(app, "rating.reject").tap()

        // 3.4: hold the dot, pick a colour.
        try waitFor(app, step: "3.4")
        element(app, "rating.label").press(forDuration: 1.0)
        // Red is in both the Label and "Tap sets" sections (menu items carry
        // no ids): the one just under the Label header.
        let header = app.staticTexts["Label"]
        XCTAssertTrue(header.waitForExistence(timeout: 5), "the label list opens")
        let reds = app.buttons.matching(identifier: "Red").allElementsBoundByIndex
        let red = reds.filter { $0.frame.midY > header.frame.midY }.min { $0.frame.midY < $1.frame.midY }
        XCTAssertNotNil(red, "Red under the Label header")
        red?.tap()
        let three = try waitFor(app, step: "done:3")
        XCTAssertEqual(three.viewerStem, "DSC00102", "chapter 3 stays on one photo")
        element(app, "demo.nextChapter").tap()

        // 4.1: on to the bird's burst (the sheep's is culled already).
        try waitFor(app, step: "4.1")
        XCTAssertTrue(hint(app).contains("filmstrip") || hint(app).contains("culled"), hint(app))
        var reached = false
        for _ in 0 ..< 16 {
            element(app, "viewer.image").swipeLeft()
            Thread.sleep(forTimeInterval: 0.4)
            if try snapshot(app).demoStep == "4.2" { reached = true; break }
        }
        let there = try snapshot(app)
        XCTAssertTrue(reached, "a burst with frames to reject: \(there)")

        // 4.2: hold ✕, reject the other frames.
        XCTAssertTrue(handIsOn(app, "rating.reject"), "hand on ✕")
        element(app, "rating.reject").press(forDuration: 1.0)
        let rest = element(app, "rating.rejectRest")
        XCTAssertTrue(rest.waitForExistence(timeout: 5), "✕'s list offers the rest of the burst")
        rest.tap()

        // 4.3: swipe down to the grid.
        try waitFor(app, step: "4.3")
        element(app, "viewer.image").swipeDown()
        try waitFor(app, step: "done:4")
        element(app, "demo.nextChapter").tap()

        // 5.1–5.3: Filter, 5★, Export.
        try waitFor(app, step: "5.1")
        XCTAssertTrue(handIsOn(app, "grid.filter"), "hand on Filter")
        element(app, "grid.filter").tap()
        try waitFor(app, step: "5.2")
        XCTAssertTrue(handIsOn(app, "filter.kind.5"), "hand on 5★")
        element(app, "filter.kind.5").tap()
        try waitFor(app, step: "5.3")
        XCTAssertTrue(handIsOn(app, "grid.export"), "hand on Export")
        element(app, "grid.export").tap()

        // The demo stops at the Export screen; the end card waits under it.
        try waitFor(app, step: "done:5")
        XCTAssertFalse(element(app, "demo.chapterDone").exists, "nothing of the tour over the Export screen")
        element(app, "export.close").tap()
        let card = element(app, "demo.chapterDone")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the end card once Export closes")
        XCTAssertTrue(app.staticTexts["That’s the tour"].exists)
        element(app, "demo.done").tap()
        try waitFor(app, step: nil)

        // Your settings again: the viewer has your filmstrip (off).
        // (5★ still shows: DSC00103 is one.)
        element(app, "grid.tile.DSC00103").tap()
        XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
        XCTAssertEqual(try snapshot(app).showFilmstrip, false)
    }

    /// Chapters 1 and 2 with the real gestures, ending on chapter 2's card.
    @MainActor
    private func chaptersOneAndTwo(_ app: XCUIApplication) throws {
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

        // The chapter's end card leads on to chapter 2.
        try waitFor(app, step: "done:1")
        XCTAssertTrue(element(app, "demo.chapterDone").exists)
        element(app, "demo.nextChapter").tap()

        // 2.1: still at 100%, so first back to fit; then swipe up.
        let start = try waitFor(app, step: "2.1")
        XCTAssertEqual(start.showAFOverlay, false, "the tour's own settings: focus points start hidden")
        XCTAssertEqual(start.showFilmstrip, true, "the tour's own settings, not yours")
        XCTAssertTrue(hint(app).contains("Double-tap to fit"), hint(app))
        element(app, "viewer.image").doubleTap()
        XCTAssertTrue(waitForHint(app, containing: "Swipe up"), hint(app))
        element(app, "viewer.image").swipeUp()

        // 2.2: the hand on the AF overlay button.
        try waitFor(app, step: "2.2")
        XCTAssertTrue(hint(app).contains("AF overlay"), hint(app))
        XCTAssertTrue(handIsOn(app, "details.afToggle"), "hand on the AF overlay button")
        element(app, "details.afToggle").tap()

        // 2.3: swipe down closes the details.
        let on = try waitFor(app, step: "2.3")
        XCTAssertEqual(on.showAFOverlay, true)
        XCTAssertTrue(hint(app).contains("Swipe down"), hint(app))
        element(app, "viewer.image").swipeDown()

        // The chapter's end card.
        let end = try waitFor(app, step: "done:2")
        XCTAssertEqual(end.detailsOpen, false)
        XCTAssertTrue(element(app, "demo.chapterDone").exists)
    }

    @MainActor
    private func waitForHint(_ app: XCUIApplication, containing text: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let hint = element(app, "demo.hint")
            if hint.exists, hint.label.contains(text) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    @MainActor
    func testStopEndsTheTourAndKeepsTheDemo() throws {
        let app = XCUIApplication()
        app.launchArguments = Self.launch
        app.launch()
        try waitFor(app, step: "1.1", timeout: 90)
        element(app, "demo.stop").tap()
        let after = try waitFor(app, step: nil)
        XCTAssertEqual(after.screen, "shoot")
        XCTAssertEqual(after.demo, true)
        XCTAssertFalse(element(app, "demo.hint").exists)
        // Your settings are back: the viewer has your filmstrip (off).
        element(app, "grid.tile.DSC00101").tap()
        XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
        XCTAssertEqual(try snapshot(app).showFilmstrip, false)
    }
}
