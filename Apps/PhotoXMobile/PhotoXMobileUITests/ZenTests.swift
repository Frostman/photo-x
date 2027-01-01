import XCTest

/// Zen: the grid and viewer without scores, and nothing to rate with.
/// Checks the model (test snapshot) and what's on screen.
final class ZenTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var zen: Bool?
        var zenPhotoOnly: Bool?
        var rated: Int?
        var rejected: Int?
        var shown: Int?
        var viewerStem: String?
        var viewerIsClip: Bool?
        var barColumn: String?
    }

    private var isDuo: Bool { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("Duo") == true }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"] + arguments
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor @discardableResult
    private func wait(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10, _ check: (Snapshot) -> Bool) throws -> Snapshot {
        let e = element(app, "test.snapshot")
        XCTAssertTrue(e.waitForExistence(timeout: 10), "test snapshot missing")
        let end = Date().addingTimeInterval(timeout)
        while true {
            let now = try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(e.value as? String).utf8))
            if check(now) { return now }
            if Date() > end {
                XCTFail("\(what): \(now)")
                return now
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Not there, or (where its room is kept) can't be tapped or read.
    @MainActor
    private func gone(_ app: XCUIApplication, _ ids: [String], _ where: String) {
        let end = Date().addingTimeInterval(5)
        for id in ids {
            let e = element(app, id)
            while e.exists, e.isHittable, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
            XCTAssertFalse(e.exists && e.isHittable, "\(id) still there (\(`where`))")
        }
    }

    @MainActor
    private func frames(_ app: XCUIApplication, _ ids: [String]) -> [CGRect] { ids.map { element(app, $0).frame } }

    private func same(_ a: [CGRect], _ b: [CGRect], _ ids: [String], _ where: String) {
        for (i, id) in ids.enumerated() {
            XCTAssertEqual(a[i].midX, b[i].midX, accuracy: 1, "\(id) moved (\(`where`))")
            XCTAssertEqual(a[i].midY, b[i].midY, accuracy: 1, "\(id) moved (\(`where`))")
        }
    }

    @MainActor
    private func there(_ app: XCUIApplication, _ ids: [String], _ where: String) {
        for id in ids {
            XCTAssertTrue(element(app, id).waitForExistence(timeout: 5), "\(id) missing (\(`where`))")
            XCTAssertTrue(element(app, id).isHittable, "\(id) can't be tapped (\(`where`))")
        }
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The grid's scores go and come back, nothing moves, the filter stays;
    /// the viewer has nothing to rate with, by touch or key.
    @MainActor
    func testScoresGoAndNothingRates() throws {
        // Photo 1 is 5★; others have stars, a reject or a label (TestLaunch).
        let app = launch(["-PhotoXFixture", "synthetic:24", "-PhotoXFixtureScores", "mixed", "-PhotoXFixtureBursts", "YES"])
        let first = element(app, "grid.tile.DSC00001")
        XCTAssertTrue(first.waitForExistence(timeout: 20), "shoot never opened")
        let before = try wait(app, "scores read") { ($0.rated ?? 0) > 0 && $0.zen == false }
        let labels = (1 ... 6).map { element(app, "grid.tile.DSC0000\($0)").label }
        XCTAssertTrue(labels.contains { $0.contains("star") } && labels.contains { $0.contains("rejected") }, "\(labels)")
        XCTAssertTrue(element(app, "shoot.stats").exists)
        let kept = ["location.chip", "grid.filter", "grid.more", "grid.tile.DSC00001", "grid.saveStatus"]
        let grid = frames(app, kept)
        shot(app, "zen-grid-off")

        app.tapGridMenu("grid.zen")
        try wait(app, "Zen on") { $0.zen == true }
        gone(app, ["shoot.stats"], "Zen's grid")
        XCTAssertTrue(element(app, "shoot.total").exists, "how many photos stays")
        for n in 1 ... 6 {
            let label = element(app, "grid.tile.DSC0000\(n)").label
            XCTAssertFalse(label.contains("star") || label.contains("rejected"), label)
        }
        same(grid, frames(app, kept), kept, "grid")
        shot(app, "zen-grid-on")

        first.tap()
        try wait(app, "viewer") { $0.viewerStem == "DSC00001" }
        there(app, ["viewer.position", "viewer.close", "viewer.details", "viewer.filmstrip"], "Zen's viewer")
        gone(app, ["score.pill", "rating.star", "rating.label", "rating.reject", "viewer.info", "viewer.exposure"], "Zen's viewer")
        shot(app, "zen-viewer-on")
        let left = ["viewer.position", "viewer.close", "viewer.details", "viewer.filmstrip"]
        var viewer = frames(app, left)
        // Typed keys don't reach the app on the Duo simulator.
        if !isDuo {
            for key in ["4", "r", "g"] { app.typeKey(key, modifierFlags: []) }
            app.typeKey("1", modifierFlags: .shift)
            app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: [])
            // The arrow went last, so the others have been seen by now.
            let now = try wait(app, "arrows still move") { $0.viewerStem == "DSC00002" }
            XCTAssertEqual(now.rated, before.rated)
            XCTAssertEqual(now.rejected, before.rejected)
            app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: [])
            try wait(app, "back") { $0.viewerStem == "DSC00001" }
            Thread.sleep(forTimeInterval: 0.5)
            viewer = frames(app, left)
            app.typeKey("h", modifierFlags: [])
        } else {
            app.tapZenInDetails()
        }
        let off = try wait(app, "Zen off") { $0.zen == false }
        XCTAssertEqual(off.rated, before.rated)
        there(app, ["score.pill", "rating.star", "rating.label", "rating.reject", "viewer.close"], "after Zen")
        // As it was: 5★ and no label, whatever was typed.
        XCTAssertEqual(element(app, "score.pill").label, "5★")
        same(viewer, frames(app, left), left, "viewer")
        shot(app, "zen-viewer-off")
        app.tapZenInDetails()
        try wait(app, "on again") { $0.zen == true }
        element(app, "viewer.close").tap()
        // One switch for both.
        XCTAssertTrue(element(app, "shoot.total").waitForExistence(timeout: 5))
        app.tapGridMenu("grid.zen")
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 5), "the counts are back")
    }

    /// iPhones narrower than the test simulators' (375 and 402 pt): every
    /// button of the header and the viewer's row on screen, none over
    /// another or a pill, also on a burst's frame with 5★.
    @MainActor
    func testNarrowPhones() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.contains("17 Pro Max") == true,
                          "a strip of the iPhone 17 Pro Max's screen")
        for width in [375.0, 402.0] {
            let app = launch(["-PhotoXFixture", "synthetic:24", "-PhotoXFixtureScores", "mixed", "-PhotoXFixtureBursts", "YES",
                              "-PhotoXWidth", "\(Int(width))"])
            let tile = element(app, "grid.tile.DSC00007")
            XCTAssertTrue(tile.waitForExistence(timeout: 20), "shoot never opened")
            let window = app.windows.firstMatch.frame
            let strip = CGRect(x: window.midX - width / 2, y: window.minY, width: width, height: window.height).insetBy(dx: -0.5, dy: 0)
            func check(_ ids: [String], _ where: String) {
                there(app, ids, `where`)
                let all = frames(app, ids)
                for (i, f) in all.enumerated() {
                    XCTAssertTrue(strip.contains(f), "\(ids[i]) \(f) outside \(strip) (\(`where`))")
                    for (k, g) in all[..<i].enumerated() where f.intersection(g).width > 1 && f.intersection(g).height > 1 {
                        XCTFail("\(ids[i]) \(f) over \(ids[k]) \(g) (\(`where`))")
                    }
                }
            }
            check(["location.chip", "grid.bursts", "grid.filter", "grid.export", "tv.button", "grid.more",
                   "shoot.close", "shoot.stats"], "grid \(width)")
            shot(app, "zen-narrow-grid-\(Int(width))")
            tile.tap()
            try wait(app, "viewer") { $0.viewerStem == "DSC00007" }
            XCTAssertEqual(element(app, "score.pill").label, "5★")
            XCTAssertTrue(element(app, "viewer.position").label.contains("burst frame"), element(app, "viewer.position").label)
            check(["viewer.position", "viewer.close", "viewer.details", "viewer.share", "viewer.filmstrip", "score.pill",
                   "rating.label", "rating.star", "rating.reject"], "viewer \(width)")
            shot(app, "zen-narrow-viewer-\(Int(width))")
            app.terminate()
        }
    }

    /// In Zen a tap on the photo leaves only the photo, a swipe still goes
    /// on, and another tap brings the controls back.
    @MainActor
    func testATapLeavesOnlyThePhoto() throws {
        let sample = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = launch(["-PhotoXFixture", sample.path])
        let tile = element(app, "grid.tile.DSC04176")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        let photo = element(app, "viewer.image")
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        // Without Zen a tap on a photo does nothing.
        photo.tap()
        Thread.sleep(forTimeInterval: 0.6)
        there(app, ["viewer.position", "viewer.close", "rating.star"], "no Zen")
        app.tapZenInDetails()
        try wait(app, "Zen on") { $0.zen == true && $0.zenPhotoOnly == false }
        let controls = ["viewer.position", "viewer.filmstrip", "viewer.close", "viewer.details", "viewer.share"]
        there(app, controls, "Zen")
        let column = try wait(app, "Zen") { _ in true }.barColumn
        let before = frames(app, controls), fitted = photo.frame
        shot(app, "zen-sample-controls")
        photo.tap()
        try wait(app, "the photo only") { $0.zenPhotoOnly == true }
        // The Duo's column too.
        gone(app, controls, "the photo only")
        Thread.sleep(forTimeInterval: 0.5)
        same([fitted], [photo.frame], ["viewer.image"], "the photo only")
        shot(app, "zen-sample-photo-only")
        photo.swipeLeft()
        try wait(app, "a swipe goes on") { $0.viewerStem != "DSC04176" && $0.zenPhotoOnly == true }
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.swipeRight()
        try wait(app, "and back") { $0.viewerStem == "DSC04176" && $0.zenPhotoOnly == true }
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        try wait(app, "the controls again") { $0.zenPhotoOnly == false && $0.zen == true && $0.barColumn == column }
        there(app, controls, "after another tap")
        Thread.sleep(forTimeInterval: 0.5)
        same(before, frames(app, controls), controls, "after another tap")
        // Details go with the rest, and come back.
        element(app, "viewer.details").tap()
        XCTAssertTrue(element(app, "details.panel").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        photo.tap()
        try wait(app, "the photo only, from Details") { $0.zenPhotoOnly == true }
        gone(app, controls + ["details.panel", "details.zenToggle"], "the photo only, from Details")
        Thread.sleep(forTimeInterval: 0.5)
        same([fitted], [photo.frame], ["viewer.image"], "the photo only, from Details")
        photo.tap()
        try wait(app, "back with Details") { $0.zenPhotoOnly == false }
        there(app, ["details.zenToggle", "viewer.close"], "back with Details")
        // And the buttons work, not just show.
        element(app, "details.zenToggle").tap()
        try wait(app, "Zen off in Details") { $0.zen == false }
        element(app, "viewer.close").tap()
        try wait(app, "back in the grid") { $0.viewerStem == nil }
    }

    /// On a clip the tap takes its bar along.
    @MainActor
    func testAClipsBarGoesWithTheControls() throws {
        let app = launch(["-PhotoXFixture", "videos:m4root:3"])
        let tile = element(app, "grid.tile.C0001")
        XCTAssertTrue(tile.waitForExistence(timeout: 90))
        tile.tap()
        try wait(app, "a clip", timeout: 30) { $0.viewerIsClip == true }
        XCTAssertTrue(element(app, "viewer.play").waitForExistence(timeout: 15))
        app.tapZenInDetails()
        there(app, ["viewer.play", "viewer.position"], "Zen on a clip")
        let picture = element(app, "viewer.image")
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        try wait(app, "the clip only") { $0.zenPhotoOnly == true }
        gone(app, ["viewer.play", "viewer.position"], "the clip only")
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        try wait(app, "back") { $0.zenPhotoOnly == false }
        there(app, ["viewer.play", "viewer.position"], "back")
    }
}
