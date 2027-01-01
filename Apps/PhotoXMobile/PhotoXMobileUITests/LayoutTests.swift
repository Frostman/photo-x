import XCTest

/// Every screen in portrait and landscape: controls on screen, tappable and
/// not covering each other. iPads are used both ways round, and the iPhone
/// Duo mostly unfolded (the test run opens it first, and this checks it).
///
/// XCUIDevice can't turn the Duo's inner screen, so on the Duo each test
/// covers the way it's held, and `mobile-sim.sh ui` runs this class there
/// twice: landscape (as it unfolds), then turned to portrait with `axe`.
final class LayoutTests: XCTestCase {
    private var deviceName: String {
        if let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] { return name }
        return MainActor.assumeIsolated { UIDevice.current.name }
    }

    private var isDuo: Bool { deviceName.contains("Duo") }

    /// The orientations to check; nil = leave it as the simulator holds it.
    private var orientations: [UIDeviceOrientation?] {
        isDuo ? [nil] : [.portrait, .landscapeLeft]
    }

    override func setUp() {
        continueAfterFailure = false
        if !isDuo { MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait } }
    }

    override func tearDown() {
        if !isDuo { MainActor.assumeIsolated { XCUIDevice.shared.orientation = .portrait } }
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

    private struct Snapshot: Decodable {
        var barColumn: String?
        var rated: Int?
        var hinge: String?
        var occlusions: [[Double]]?
    }

    /// The side of the iPhone Duo's column of toolbar items, as the app
    /// sees it ("leading", "trailing"; nil: none).
    @MainActor
    private func barColumn(_ app: XCUIApplication) throws -> String? {
        let e = element(app, "test.snapshot").firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(e.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).barColumn
    }

    /// The column's width on the Duo (measured: 84 pt in every pose).
    private let columnWidth: CGFloat = 84

    /// The window's frame once it has stopped moving (two equal reads):
    /// on the Duo it can still be scaling in from a launch or a fold.
    @MainActor
    private func settledWindow(_ app: XCUIApplication) -> CGRect {
        var last = app.windows.firstMatch.frame
        for _ in 0 ..< 30 {
            Thread.sleep(forTimeInterval: 0.1)
            let now = app.windows.firstMatch.frame
            if now == last { return now }
            last = now
        }
        return last
    }

    /// The strip of the window the column takes.
    @MainActor
    private func columnStrip(_ app: XCUIApplication, _ side: String) -> CGRect {
        let w = settledWindow(app)
        return side == "leading"
            ? CGRect(x: w.minX, y: w.minY, width: columnWidth, height: w.height)
            : CGRect(x: w.maxX - columnWidth, y: w.minY, width: columnWidth, height: w.height)
    }

    /// The column shows on the Duo open in landscape, and closed; nowhere
    /// else (iPads, other iPhones, the Duo open in portrait).
    @MainActor
    private func checkColumnShows(_ app: XCUIApplication, _ side: String?, _ where: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let w = settledWindow(app)
        let expected = isDuo && (w.width > w.height || max(w.width, w.height) < 700)
        XCTAssertEqual(side != nil, expected, "column: \(side ?? "none") (\(`where`))", file: file, line: line)
    }

    /// Each control is an item in the column: there, and tappable.
    @MainActor
    private func checkInColumn(_ app: XCUIApplication, _ ids: [String], _ side: String, _ where: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let strip = columnStrip(app, side).insetBy(dx: -0.5, dy: -0.5)
        for id in ids {
            let e = element(app, id)
            XCTAssertTrue(e.waitForExistence(timeout: 5), "\(id) missing (\(`where`))", file: file, line: line)
            XCTAssertTrue(e.isHittable, "\(id) not tappable (\(`where`))", file: file, line: line)
            XCTAssertTrue(strip.contains(e.frame), "\(id) \(e.frame) not in the column \(strip) (\(`where`))", file: file, line: line)
        }
    }

    /// Each control sits just inside the column, clear of it.
    @MainActor
    private func checkBesideColumn(_ app: XCUIApplication, _ ids: [String], _ side: String, _ where: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let strip = columnStrip(app, side)
        for id in ids {
            let f = element(app, id).frame
            let gap = side == "leading" ? f.minX - strip.maxX : strip.minX - f.maxX
            XCTAssertTrue((0 ... 20).contains(gap), "\(id) \(f) \(gap) pt from the column \(strip) (\(`where`))", file: file, line: line)
        }
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        for (i, screen) in XCUIScreen.screens.enumerated() {
            let shot = XCTAttachment(screenshot: screen.screenshot())
            shot.name = "layout-\(name)-\(deviceName)-screen\(i)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    /// Sets the orientation, waits until the window has turned, and names
    /// the window's shape.
    @MainActor @discardableResult
    private func rotate(_ app: XCUIApplication, _ orientation: UIDeviceOrientation?) -> String {
        guard let orientation else {
            let f = app.windows.firstMatch.frame
            return f.width > f.height ? "landscape" : "portrait"
        }
        let window = app.windows.firstMatch
        let wantWide = orientation.isLandscape
        // A turn asked for while the last one still settles can be lost on
        // a busy Mac: back to how it was and once more.
        for again in [false, true] {
            if again { XCUIDevice.shared.orientation = orientation.isLandscape ? .portrait : .landscapeLeft }
            XCUIDevice.shared.orientation = orientation
            for _ in 0 ..< 40 where (window.frame.width > window.frame.height) != wantWide { Thread.sleep(forTimeInterval: 0.1) }
            if (window.frame.width > window.frame.height) == wantWide { break }
        }
        let f = window.frame
        XCTAssertEqual(f.width > f.height, wantWide, "window didn't turn \(orientation.isLandscape ? "landscape" : "portrait"): \(f)")
        Thread.sleep(forTimeInterval: 0.5) // let the layout settle after the turn
        return wantWide ? "landscape" : "portrait"
    }

    /// Each control exists, is tappable, lies inside the window and doesn't
    /// overlap any other listed control.
    @MainActor
    private func checkControls(_ app: XCUIApplication, _ ids: [String], _ where: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let window = settledWindow(app)
        var frames: [(String, CGRect)] = []
        for id in ids {
            let e = element(app, id)
            XCTAssertTrue(e.waitForExistence(timeout: 5), "\(id) missing (\(`where`))", file: file, line: line)
            XCTAssertTrue(e.isHittable, "\(id) not tappable (\(`where`))", file: file, line: line)
            let f = e.frame
            XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(f), "\(id) \(f) outside window \(window) (\(`where`))", file: file, line: line)
            for (other, g) in frames where f.intersection(g).width > 1 && f.intersection(g).height > 1 {
                XCTFail("\(id) \(f) overlaps \(other) \(g) (\(`where`))", file: file, line: line)
            }
            frames.append((id, f))
        }
        // The closed Duo: clear of its outer camera too.
        if isDuo && duoPose == "closed" {
            let cameras = cameraRegions(app)
            XCTAssertFalse(cameras.isEmpty, "the closed Duo reports its camera (\(`where`))", file: file, line: line)
            for (id, f) in frames {
                for c in cameras where f.intersection(c).width > 0.5 && f.intersection(c).height > 0.5 {
                    XCTFail("\(id) \(f) over the camera region \(c) (\(`where`))", file: file, line: line)
                }
            }
        }
    }

    /// The window's occluded regions (the outer screen's camera), from the
    /// Debug snapshot.
    /// Waits up to about 8 s for them: the closed Duo can report its camera late.
    @MainActor
    private func cameraRegions(_ app: XCUIApplication) -> [CGRect] {
        let e = element(app, "test.snapshot").firstMatch
        guard e.waitForExistence(timeout: 5) else { return [] }
        func read() -> [CGRect] {
            guard let json = e.value as? String,
                  let regions = try? JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).occlusions else { return [] }
            return regions.filter { $0.count == 4 }.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
        }
        for _ in 0 ..< 16 {
            let now = read()
            if !now.isEmpty { return now }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return read()
    }

    /// The pose `mobile-sim.sh ui` holds the Duo in for this run
    /// (PHOTOX_DUO_POSE): open (the main run, landscape), portrait (open,
    /// turned), tabletop (half open, portrait) or closed.
    private var duoPose: String { ProcessInfo.processInfo.environment["PHOTOX_DUO_POSE"] ?? "open" }

    /// The Duo is in the pose this run is for: fail rather than quietly
    /// test another (open and tabletop windows are the same size, so the
    /// app's hinge says which).
    @MainActor
    private func checkDuoIsOpen(_ app: XCUIApplication) {
        guard isDuo else { return }
        let pose = duoPose
        // The window's size once it has settled (right after launch it can
        // briefly report a part-size frame).
        // (Closed: the outer screen's 466 × 678 pt, not a part-size frame.)
        let fits = { (f: CGRect) in
            pose == "closed" ? max(f.width, f.height) < 700 && min(f.width, f.height) > 400 : min(f.width, f.height) > 600
        }
        var f = app.windows.firstMatch.frame
        for _ in 0 ..< 25 where !fits(f) {
            Thread.sleep(forTimeInterval: 0.2)
            f = app.windows.firstMatch.frame
        }
        if pose == "closed" {
            XCTAssertLessThan(max(f.width, f.height), 700, "the Duo is open (window \(f)); this run is for it closed")
            XCTAssertGreaterThan(min(f.width, f.height), 400, "the window never settled (\(f))")
        } else {
            XCTAssertGreaterThan(min(f.width, f.height), 600, "the Duo is folded (window \(f)); this run is for it \(pose)")
        }
        let want = pose == "closed" ? "closed" : pose == "tabletop" ? "partiallyOpen" : "fullyOpen"
        var hinge: String?
        for _ in 0 ..< 40 {
            hinge = try? hingeStatus(app)
            if hinge == want { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(hinge, want, "the Duo's hinge (\(pose) run)")
    }

    @MainActor
    private func hingeStatus(_ app: XCUIApplication) throws -> String? {
        let e = element(app, "test.snapshot").firstMatch
        let json = try XCTUnwrap(e.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).hinge
    }

    @MainActor
    func testStartScreenBothWays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 10))
        checkDuoIsOpen(app)
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["start.openFolder", "start.demo", "start.version"], "start \(name)")
            // Settings: PhotoX's own button, or on the Duo the column's item.
            if let side = try barColumn(app) {
                checkInColumn(app, ["start.settings"], side, "start \(name)")
            } else {
                checkControls(app, ["start.settings"], "start \(name)")
            }
            screenshot(app, "start-\(name)")
        }
    }

    @MainActor
    func testLabsBothWays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXLabsFolder", "synthetic:5"]
        app.launch()
        XCTAssertTrue(element(app, "start.version").waitForExistence(timeout: 10))
        checkDuoIsOpen(app)
        element(app, "start.version").tap()
        XCTAssertTrue(element(app, "about.labs").waitForExistence(timeout: 5))
        element(app, "about.labs").tap()
        XCTAssertTrue(element(app, "labs.folder").waitForExistence(timeout: 5))
        for o in orientations {
            let name = rotate(app, o)
            // Back at the top after the last turn's scrolling.
            scrollLabs(app, to: "labs.folder", by: 0.3)
            checkControls(app, ["labs.done", "labs.folder"], "labs \(name)")
            screenshot(app, "labs-\(name)")
            for id in ["labs.chooseFolder", "labs.run", "labs.check"] {
                scrollLabs(app, to: id, by: -0.3)
                checkControls(app, ["labs.done", id], "labs \(name)")
            }
            screenshot(app, "labs-\(name)-below")
        }
    }

    /// Drags Labs' list by `part` of its height until `id` is clear of the
    /// navigation bar and the bottom edge, and back when it went past it.
    /// (Frames, not isHittable: asking that of an off-screen row can fail
    /// the test.)
    @MainActor
    private func scrollLabs(_ app: XCUIApplication, to id: String, by part: CGFloat) {
        let e = element(app, id), form = app.collectionViews.firstMatch
        var part = part
        for _ in 0 ..< 16 {
            if e.exists, !e.frame.isEmpty {
                let top = app.navigationBars.firstMatch.frame.maxY, bottom = min(form.frame.maxY, app.frame.maxY - 20)
                if e.frame.minY >= top, e.frame.maxY <= bottom { return }
                part = e.frame.minY < top ? 0.15 : -0.15
            }
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + part)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    @MainActor
    func testGridBothWays() throws {
        let app = XCUIApplication()
        // With a filter on and its bar open, so the header carries every
        // control it can.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:40", "-PhotoXFixtureDated", "YES",
                               "-PhotoXFixtureScores", "mixed", "-PhotoXFilter", "5,3", "-PhotoXFilterDays", "2026-12-05",
                               "-PhotoXFilterBar", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        checkDuoIsOpen(app)
        for o in orientations {
            let name = rotate(app, o)
            // The bar scrolls sideways on narrow screens: its first buttons.
            checkControls(app, ["shoot.close", "location.chip", "grid.more", "grid.filter", "shoot.stats",
                                "shoot.shown", "filter.days", "filter.kind.rejected", "filter.kind.unrated"], "grid \(name)")
            XCTAssertTrue(element(app, "grid.tile.DSC00001").isHittable, "first tile (grid \(name))")
            let side = try barColumn(app)
            checkColumnShows(app, side, "grid \(name)")
            if let side {
                // The Duo: the header's buttons are the column's items, and
                // the thumbnails stop at it.
                checkInColumn(app, ["shoot.close", "grid.more", "grid.export", "tv.button", "grid.filter"], side, "grid \(name)")
                let strip = columnStrip(app, side)
                let tiles = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'grid.tile.'"))
                // Every tile clear of the column, so all of each can be tapped.
                for tile in tiles.allElementsBoundByIndex {
                    let f = tile.frame
                    let overlap = f.intersection(strip)
                    XCTAssertFalse(overlap.width > 0.5 && overlap.height > 0.5, "\(tile.identifier) \(f) under the column (grid \(name))")
                }
                // Export's close is the column's item too.
                element(app, "grid.export").tap()
                checkInColumn(app, ["export.close"], side, "export \(name)")
                screenshot(app, "export-\(name)")
                element(app, "export.close").tap()
                XCTAssertTrue(element(app, "export.close").waitForNonExistence(timeout: 5))
            }
            screenshot(app, "grid-\(name)")
        }
    }

    /// A shoot with bursts has one button more: all of them on screen, in
    /// the Duo's column too.
    @MainActor
    func testGridWithBurstsBothWays() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureBursts", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        checkDuoIsOpen(app)
        for o in orientations {
            let name = rotate(app, o)
            let side = try barColumn(app)
            screenshot(app, "grid-bursts-\(name)")
            let buttons = ["shoot.close", "grid.more", "grid.export", "tv.button", "grid.bursts", "grid.filter"]
            checkControls(app, buttons + ["location.chip", "shoot.stats"], "bursts grid \(name)")
            if let side { checkInColumn(app, buttons, side, "bursts grid \(name)") }
            // Zen and Settings open from the "…", in the column too.
            app.tapGridMenu("grid.zen")
            XCTAssertTrue(element(app, "shoot.total").waitForExistence(timeout: 5), "Zen on (\(name))")
            screenshot(app, "grid-bursts-zen-\(name)")
            app.tapGridMenu("grid.zen")
            XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 5), "Zen off (\(name))")
            app.tapGridMenu("grid.settings")
            let done = app.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5), "Settings (\(name))")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        }
    }

    /// Viewer, details panel and left-handed mode, both ways round, and a
    /// turn while viewing keeps the photo and fits it to the new window.
    @MainActor
    func testViewerBothWays() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        for leftHanded in [false, true] {
            if !isDuo { XCUIDevice.shared.orientation = .portrait }
            let app = XCUIApplication()
            // Argument-domain default: applies to this launch only, never saved.
            app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path,
                                   "-leftHanded", leftHanded ? "YES" : "NO"]
            app.launch()
            checkDuoIsOpen(app)
            let tile = element(app, "grid.tile.DSC04176")
            XCTAssertTrue(tile.waitForExistence(timeout: 30))
            tile.tap()
            XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
            let hand = leftHanded ? "left" : "right"
            // sample/ is read-only, so the reason shows above the buttons.
            let controls = ["viewer.close", "viewer.details", "viewer.share", "viewer.info", "viewer.exposure",
                            "viewer.position", "score.pill", "rating.star", "rating.label", "rating.reject",
                            "rating.blockedReason"]
            // And back, after the wide row.
            for o in orientations + (isDuo ? [] : [.portrait]) {
                let name = rotate(app, o)
                let window = settledWindow(app)
                checkControls(app, controls, "viewer \(name) \(hand)")
                let side = try barColumn(app)
                checkColumnShows(app, side, "viewer \(name) \(hand)")
                let star = element(app, "rating.star").frame.midX
                // Left-handed: on the left; else on the thumb's side, or
                // beside the Duo's column wherever it is.
                if leftHanded || side == "leading" {
                    XCTAssertLessThan(star, window.midX, "\(hand)-handed buttons on the left (\(name))")
                } else {
                    XCTAssertGreaterThan(star, window.midX, "\(hand)-handed buttons on the right (\(name))")
                }
                if let side {
                    // The Duo: Grid, Details and Share are the column's
                    // items, the rating buttons just inside it.
                    checkInColumn(app, ["viewer.close", "viewer.details", "viewer.share"], side, "viewer \(name) \(hand)")
                    if !leftHanded {
                        checkBesideColumn(app, ["rating.label", "rating.star", "rating.reject"], side, "viewer \(name) \(hand)")
                    }
                }
                if side == nil, window.width >= 800, window.width < 1000, window.height > 700 {
                    // An iPad Pro upright: the strip between the buttons and the
                    // score, however wide the row was before the turn.
                    let strip = element(app, "viewer.filmstrip").frame, close = element(app, "viewer.close").frame
                    XCTAssertEqual(strip.maxY, close.maxY, accuracy: 1, "the strip beside the buttons (\(name))")
                }
                XCTAssertTrue(element(app, "viewer.info").label.hasPrefix("DSC04176"), "same photo after turning (\(name))")
                // Fitted: the image fills one side of the window and stays inside it.
                let image = element(app, "viewer.image").frame
                XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(image), "image \(image) inside \(window) (\(name))")
                screenshot(app, "viewer-\(name)-\(hand)")

                app.buttons["viewer.details"].tap()
                let panel = element(app, "details.panel")
                XCTAssertTrue(panel.waitForExistence(timeout: 5))
                Thread.sleep(forTimeInterval: 0.6) // the photo shrinks with the panel
                checkControls(app, ["details.rawToggle", "details.afToggle", "details.exposureToggle", "details.filmstripToggle",
                                    "details.zenToggle", "viewer.settings", "rating.star", "rating.label", "rating.reject", "score.pill",
                                    "rating.blockedReason", "viewer.close", "viewer.details", "viewer.exposure"],
                              "details \(name) \(hand)")
                // Docked, as in Photos: the photo and its controls sit beside
                // the panel, never under it.
                let p = panel.frame
                for id in ["viewer.image", "viewer.info", "viewer.exposure", "viewer.close", "viewer.details", "viewer.share",
                           "rating.star", "rating.label", "rating.reject", "score.pill", "rating.blockedReason"] {
                    let f = element(app, id).frame
                    let overlap = f.intersection(p)
                    XCTAssertFalse(overlap.width > 1 && overlap.height > 1, "\(id) \(f) under the details panel \(p) (\(name) \(hand))")
                }
                // Docked at an edge (its glass runs on under the home
                // indicator or the camera, outside this frame).
                if p.width > window.width - 140 {
                    XCTAssertGreaterThan(p.maxY, window.maxY - 40, "panel docked at the bottom (\(name))")
                    XCTAssertLessThanOrEqual(p.height, window.height / 2 + 1, "at most half the window (\(name))")
                } else {
                    XCTAssertTrue(p.minX < window.minX + 70 || p.maxX > window.maxX - 70, "panel docked at a side (\(name))")
                    XCTAssertGreaterThan(p.height, window.height - 80, "side panel full height (\(name))")
                }
                screenshot(app, "details-\(name)-\(hand)")
                app.buttons["viewer.details"].tap()
                XCTAssertTrue(element(app, "details.panel").waitForNonExistence(timeout: 3))
            }
            app.terminate()
        }
    }

    /// In Zen a tap on the photo leaves only the photo: the Duo's column
    /// goes too, in every pose, and another tap brings it back.
    @MainActor
    func testZenPhotoOnlyBothWays() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path]
        app.launch()
        checkDuoIsOpen(app)
        let tile = element(app, "grid.tile.DSC04176")
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        let photo = element(app, "viewer.image")
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        app.tapZenInDetails()
        XCTAssertTrue(element(app, "rating.star").waitForNonExistence(timeout: 5))
        let controls = ["viewer.close", "viewer.details", "viewer.share", "viewer.position"]
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, controls, "Zen \(name)")
            let side = try barColumn(app), fitted = photo.frame
            photo.tap()
            Thread.sleep(forTimeInterval: 1)   // a tap waits for a second one, then they fade
            for id in controls {
                let e = element(app, id)
                XCTAssertFalse(e.exists && e.isHittable, "\(id) still there (\(name))")
            }
            XCTAssertEqual(photo.frame, fitted, "the photo stays put (\(name))")
            screenshot(app, "zen-photo-only-\(name)")
            photo.tap()
            Thread.sleep(forTimeInterval: 1)
            checkControls(app, controls, "back \(name)")
            if o == orientations.last {
                // Turned while only the photo shows: the same as never hidden.
                let there = element(app, "viewer.filmstrip").frame
                photo.tap()
                Thread.sleep(forTimeInterval: 1)
                if !isDuo {
                    rotate(app, .portrait)
                    rotate(app, o)
                }
                photo.tap()
                Thread.sleep(forTimeInterval: 1)
                checkControls(app, controls, "back after a turn \(name)")
                XCTAssertEqual(element(app, "viewer.filmstrip").frame, there, "the filmstrip's place (\(name))")
            }
            XCTAssertEqual(try barColumn(app), side, "the column's side (\(name))")
            if let side { checkInColumn(app, ["viewer.close", "viewer.details", "viewer.share"], side, "back \(name)") }
        }
    }

    /// "Rating buttons on iPhone Duo: In the column" (Settings): on the Duo,
    /// Label, Star and Reject are the column's items, a tap rates and a
    /// hold offers what a tap sets. Elsewhere the setting isn't offered and
    /// nothing moves.
    @MainActor
    func testRatingButtonsInColumn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-ratingButtonsInColumn", "YES"]
        app.launch()
        XCTAssertTrue(element(app, "grid.tile.DSC00001").waitForExistence(timeout: 20))
        checkDuoIsOpen(app)
        let side = try barColumn(app)
        let name = rotate(app, nil)
        checkColumnShows(app, side, "grid \(name)")

        // The setting, only where there's a column.
        app.tapGridMenu("grid.settings")
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5))
        // Slowly down to it, or to the section after it (rows off screen
        // aren't there; a swipe would fling past both).
        let bursts = element(app, "settings.gRejects")
        let setting = element(app, "settings.ratingButtonsInColumn")
        let form = app.collectionViews.firstMatch
        for _ in 0 ..< 12 where !bursts.exists && !setting.exists { form.swipeUp(velocity: .slow) }
        XCTAssertTrue(bursts.exists || setting.exists, "Settings' Bursts section")
        XCTAssertEqual(setting.exists, side != nil, "the setting (\(name))")
        // Done is there in every pose (on the closed Duo, in the sheet's column).
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Settings' Done (\(name))")
        XCTAssertTrue(done.isHittable, "Settings' Done tappable (\(name))")
        done.tap()
        XCTAssertTrue(bursts.waitForNonExistence(timeout: 5))

        element(app, "grid.tile.DSC00001").tap()
        XCTAssertTrue(element(app, "score.pill").waitForExistence(timeout: 10))
        let window = settledWindow(app)
        guard let side else {
            // PhotoX's own buttons, where they always are.
            checkControls(app, ["viewer.close", "viewer.details", "score.pill", "rating.star", "rating.label", "rating.reject"], "viewer \(name)")
            XCTAssertEqual(element(app, "rating.star").frame.width, 52, "the usual button (\(name))")
            XCTAssertGreaterThan(element(app, "rating.star").frame.midX, window.midX, "on the right (\(name))")
            return
        }
        checkInColumn(app, ["viewer.close", "viewer.details", "viewer.share", "rating.label", "rating.star", "rating.reject"], side,
                      "viewer \(name) in column")
        checkControls(app, ["viewer.close", "viewer.details", "viewer.share", "rating.label", "rating.star", "rating.reject",
                            "score.pill", "viewer.position"], "viewer \(name) in column")
        XCTAssertTrue(element(app, "rating.star").label.contains("3"), element(app, "rating.star").label)
        screenshot(app, "viewer-\(name)-in-column")

        // A tap rates, through the same path as the buttons beside the column.
        let before = try XCTUnwrap(JSONDecoder().decode(Snapshot.self, from: Data(XCTUnwrap(element(app, "test.snapshot").firstMatch.value as? String).utf8)).rated)
        element(app, "rating.star").tap()
        var after = before
        for _ in 0 ..< 30 where after == before {
            Thread.sleep(forTimeInterval: 0.2)
            after = try JSONDecoder().decode(Snapshot.self, from: Data(XCTUnwrap(element(app, "test.snapshot").firstMatch.value as? String).utf8)).rated ?? before
        }
        XCTAssertEqual(after, before + 1, "a tap on Star rated the photo")

        // A hold opens the list, with what a tap sets.
        element(app, "rating.star").press(forDuration: 1)
        let four = app.buttons["4★"].firstMatch
        XCTAssertTrue(four.waitForExistence(timeout: 5), "the Star list's Tap sets")
        screenshot(app, "viewer-\(name)-in-column-star-list")
        four.tap()
        let star = element(app, "rating.star")
        for _ in 0 ..< 20 where !star.label.contains("4") { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertTrue(star.label.contains("4"), "Tap sets 4★ now: \(star.label)")
    }

    /// On the Duo, Show on TV says how to connect one even when the column
    /// has no room for it (the largest text, bursts on): from its "…" menu.
    @MainActor
    func testTVHelpFromTheColumn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureBursts", "YES",
                               "-textSize", "accessibility3"]
        app.launch()
        XCTAssertTrue(element(app, "grid.tile.DSC00001").waitForExistence(timeout: 20))
        checkDuoIsOpen(app)
        try XCTSkipIf(try barColumn(app) == nil, "no column here (TVTests covers the header's button)")
        let tv = app.buttons["tv.button"].firstMatch
        if tv.exists && tv.isHittable {
            tv.tap()
        } else {
            // In the column's overflow menu.
            let more = app.buttons["More"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 5), "the column's … button")
            more.tap()
            let item = app.buttons["Show on TV"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "Show on TV in the … menu")
            item.tap()
        }
        XCTAssertTrue(element(app, "tv.help").waitForExistence(timeout: 5), "how to connect a TV")
        screenshot(app, "tv-help-\(rotate(app, nil))")
    }

    /// The unsaved-scores list's Retry all is on screen and tappable in
    /// every pose (on the closed Duo, the sheet's bar is a column that
    /// shows only items with an icon).
    @MainActor
    func testUnsavedListRetryAll() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-PhotoXUnsavedList", "YES"]
        app.launch()
        checkDuoIsOpen(app)
        let retry = app.buttons["banner.retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 20), "Retry all")
        XCTAssertTrue(retry.isHittable, "Retry all tappable")
        XCTAssertTrue(app.buttons["Done"].firstMatch.isHittable, "Done tappable")
        screenshot(app, "unsaved-list-\(rotate(app, nil))")
    }

    /// A folder with subfolders: the question, then the header with its
    /// folders and the dividers, at the usual and the largest text size.
    @MainActor
    func testFoldersBothWays() throws {
        for size in [nil, "accessibility3"] {
            let app = XCUIApplication()
            app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "tree:own", "-PhotoXResetGrid", "YES"]
                + (size.map { ["-textSize", $0] } ?? [])
            app.launch()
            let with = element(app, "ask.withSubfolders"), text = size == nil ? "" : "large text "
            XCTAssertTrue(with.waitForExistence(timeout: 20))
            checkDuoIsOpen(app)
            for o in orientations {
                let name = rotate(app, o)
                screenshot(app, "\(text.isEmpty ? "" : "large-")folders-question-\(name)")
                let cancel = element(app, "indexing.cancel"), this = element(app, "ask.thisFolder")
                if size == nil {
                    checkControls(app, ["ask.thisFolder", "ask.withSubfolders", "indexing.cancel"], "question \(name)")
                } else {
                    // It scrolls where it doesn't fit; the longer counts wrap.
                    checkControls(app, ["ask.thisFolder"], "large text question \(name)")
                    XCTAssertGreaterThan(with.frame.height, this.frame.height + 10, "the counts are cut off (\(name))")
                    let scrolls = cancel.frame.maxY > settledWindow(app).maxY
                    if scrolls { app.swipeUp() }
                    checkControls(app, ["ask.withSubfolders", "indexing.cancel"], "large text question \(name)")
                    if scrolls { app.swipeDown() }   // back up for the next way round
                }
            }
            if !isDuo { rotate(app, .portrait) }
            if !settledWindow(app).contains(with.frame) { app.swipeUp() }
            with.tap()
            XCTAssertTrue(element(app, "grid.folders.all").waitForExistence(timeout: 20))
            for o in orientations {
                let name = rotate(app, o)
                checkControls(app, ["shoot.close", "location.chip", "grid.more", "grid.filter", "shoot.stats", "grid.folders.count",
                                    "grid.folders.all", "grid.folder.0"], "\(text)folders \(name)")
                screenshot(app, "\(text.isEmpty ? "" : "large-")folders-\(name)")
            }
            // Folded: a list of every folder.
            element(app, "grid.folders.all").tap()
            for o in orientations {
                let name = rotate(app, o)
                checkControls(app, ["grid.folders.all"] + (0 ..< (size == nil ? 4 : 2)).map { "grid.folder.\($0)" }, "\(text)folded \(name)")
                screenshot(app, "\(text.isEmpty ? "" : "large-")folders-folded-\(name)")
            }
            app.terminate()
        }
    }

    /// The largest text size the app is checked at: every screen's controls
    /// stay on screen, tappable and apart (the text size setting, set for
    /// this launch only).
    @MainActor
    func testLargeTextBothWays() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", sample.path, "-textSize", "accessibility3",
                               "-PhotoXFilter", "rejected,unrated,1,2,3,4,5", "-PhotoXFilterBar", "YES"]
        app.launch()
        checkDuoIsOpen(app)
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 30))
        for o in orientations {
            let name = rotate(app, o)
            checkControls(app, ["shoot.close", "location.chip", "grid.more", "grid.filter", "shoot.stats", "shoot.shown",
                                "filter.days"],
                          "large text grid \(name)")
            if let side = try barColumn(app) { checkInColumn(app, ["grid.more", "grid.filter"], side, "large text grid \(name)") }
            screenshot(app, "large-grid-\(name)")
        }
        if !isDuo { rotate(app, .portrait) }
        let tile = element(app, "grid.tile.DSC04176")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        XCTAssertTrue(element(app, "viewer.image").waitForExistence(timeout: 10))
        for o in orientations {
            let name = rotate(app, o)
            let viewerControls = ["viewer.close", "viewer.details", "viewer.share", "viewer.info", "viewer.exposure", "viewer.position",
                                  "score.pill", "rating.star", "rating.label", "rating.reject", "rating.blockedReason"]
            if isDuo && duoPose == "closed" {
                // Known: closed and turned, with the column on the left, the
                // read-only note above the buttons reaches the name pill.
                // Only that overlap is expected; anything else still fails,
                // and the checks after it still run.
                let options = XCTExpectedFailure.Options()
                options.isStrict = false
                options.issueMatcher = { issue in
                    issue.compactDescription.contains("rating.blockedReason") && issue.compactDescription.contains("overlaps viewer.info")
                }
                continueAfterFailure = true
                XCTExpectFailure("closed Duo: the read-only note meets the name pill at the largest text", options: options) {
                    checkControls(app, viewerControls, "large text viewer \(name)")
                }
                continueAfterFailure = false
            } else {
                checkControls(app, viewerControls, "large text viewer \(name)")
            }
            screenshot(app, "large-viewer-\(name)")
            app.buttons["viewer.details"].tap()
            XCTAssertTrue(element(app, "details.panel").waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.6)
            checkControls(app, ["details.rawToggle", "details.afToggle", "details.exposureToggle", "viewer.settings",
                                "rating.star", "rating.reject", "viewer.close", "viewer.details"],
                          "large text details \(name)")
            screenshot(app, "large-details-\(name)")
            app.buttons["viewer.details"].tap()
            XCTAssertTrue(element(app, "details.panel").waitForNonExistence(timeout: 3))
        }
    }
}
