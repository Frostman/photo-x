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

    /// A screenshot kept with the results, to look at.
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testChaptersOneAndTwoByRealGestures() throws {
        let app = XCUIApplication()
        app.launchArguments = Self.launch
        app.launch()
        try chaptersOneAndTwo(app)

        // Stop between chapters ends the tour, the demo stays open, your settings back.
        XCTAssertEqual(element(app, "demo.chapterStop").label, "Stop")
        element(app, "demo.chapterStop").tap()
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

        // 3.4: hold the dot, pick a color.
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
        keep(app, "hint-filter")
        element(app, "grid.filter").tap()
        try waitFor(app, step: "5.2")
        XCTAssertTrue(handIsOn(app, "filter.kind.5"), "hand on 5★")
        element(app, "filter.kind.5").tap()
        try waitFor(app, step: "5.3")
        XCTAssertTrue(handIsOn(app, "grid.export"), "hand on Export")
        keep(app, "hint-export")
        element(app, "grid.export").tap()

        // The demo stops at the Export screen; the end card waits under it.
        try waitFor(app, step: "done:5")
        XCTAssertFalse(element(app, "demo.chapterDone").exists, "nothing of the tour over the Export screen")
        element(app, "export.close").tap()
        let card = element(app, "demo.chapterDone")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the end card once Export closes")
        XCTAssertTrue(app.staticTexts["That’s PhotoX"].exists)
        XCTAssertTrue(element(app, "demo.stay").exists, "Stay in the demo on the end card")
        keep(app, "end-card")

        // Phones: Done closes the demo, back to the start screen.
        if UIDevice.current.userInterfaceIdiom != .pad {
            element(app, "demo.done").tap()
            let home = try waitFor(app, step: nil)
            XCTAssertEqual(home.screen, "start")
            XCTAssertNotEqual(home.demo, true)
            XCTAssertTrue(element(app, "start.openFolder").waitForExistence(timeout: 5), "the start screen shows")
            XCTAssertFalse(app.buttons.matching(identifier: "Cancel").firstMatch.waitForExistence(timeout: 3), "no folder picker")
            return
        }
        // iPads: Open folder: the demo closes and the start screen opens the picker.
        element(app, "demo.openFolder").tap()
        let closed = try waitFor(app, step: nil)
        XCTAssertEqual(closed.screen, "start")
        XCTAssertNotEqual(closed.demo, true)
        // The system picker (out of process): dismissed if it shows its Cancel.
        // (Some layouts show two: the navigation bar's and the toolbar's.)
        let cancel = app.buttons.matching(identifier: "Cancel").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "the folder picker opens")
        cancel.tap()
    }

    /// Settings → Demo from a real shoot (here in the viewer): the folder
    /// closes and the demo opens with the tour.
    @MainActor
    func testSettingsStartsTheTour() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXStillHints", "YES", "-PhotoXFixture", "synthetic:6"]
        app.launch()
        let tile = element(app, "grid.tile.DSC00001")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        let settings = element(app, "viewer.settings")
        // (The fixture's photos are blank: the details button, not a swipe.)
        if !settings.waitForExistence(timeout: 3) { element(app, "viewer.details").tap() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the details panel's Settings")
        settings.tap()
        let row = element(app, "settings.demo.tour")
        let reset = element(app, "settings.demo.resetTips")
        let form = app.collectionViews.firstMatch
        // Scroll to the section's last row (Show tips again), so both are on screen.
        for _ in 0 ..< 8 where !(row.exists && row.isHittable && reset.exists && reset.isHittable) { form.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings → Demo")
        // Show tips again: the start screen's card comes back (done with in UI tests).
        XCTAssertTrue(reset.waitForExistence(timeout: 5) && reset.isEnabled, "tips can be shown again")
        reset.tap()
        XCTAssertFalse(reset.isEnabled, "and then they will")
        row.tap()
        let s = try startTour(app)
        XCTAssertEqual(s.demo, true)
        // Starting the demo retired the card again.
        element(app, "shoot.close").tap()
        XCTAssertTrue(element(app, "start.openFolder").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "start.demoCard").exists)
    }

    /// E3: the start screen's card, once; starting the demo from it (or
    /// dismissing it) retires it.
    @MainActor
    func testTheFirstLaunchCard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXStillHints", "YES", "-demoCardDone", "NO"]
        app.launch()
        let card = element(app, "start.demoCard")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the card on the first launch")
        element(app, "start.demoCard.dismiss").tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5), "✕ dismisses it")
        app.terminate()

        app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        element(app, "start.demoCard.start").tap()
        try startTour(app)
        element(app, "shoot.close").tap()
        let start = element(app, "start.openFolder")
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(card.exists, "starting the demo retired the card")
    }

    /// The tour opens on chapter 1's card; Start begins 1.1.
    @MainActor
    @discardableResult
    private func startTour(_ app: XCUIApplication) throws -> Snapshot {
        try waitFor(app, step: "intro", timeout: 90)
        let card = element(app, "demo.chapterDone")
        XCTAssertTrue(card.waitForExistence(timeout: 5), "chapter 1's card")
        XCTAssertTrue(card.staticTexts["Look around"].exists)
        XCTAssertEqual(element(app, "demo.chapterStop").label, "Stop")
        element(app, "demo.nextChapter").tap()
        return try waitFor(app, step: "1.1")
    }

    /// Chapters 1 and 2 with the real gestures, ending on chapter 2's card.
    @MainActor
    private func chaptersOneAndTwo(_ app: XCUIApplication) throws {
        try startTour(app)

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
        try startTour(app)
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
