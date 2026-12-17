import XCTest

/// Photos on a TV: the phone side. Checks the model (test snapshot) and
/// the TV buttons. (The simulators can't attach a TV that iOS offers to
/// apps, so the TV picture itself is checked on a device.)
final class TVTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var viewerStem: String?
        var tvAvailable: Bool?
        var tvOn: Bool?
        var tvPresenting: Bool?
        var tvViewport: [Double]?
        var tvViewportPhoto: String?
        var viewerZoomPercent: Int?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10,
                         _ ok: (Snapshot) -> Bool) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let s = try snapshot(app)
            if ok(s) { return s }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let s = try snapshot(app)
        XCTFail("\(what): \(s)")
        return s
    }

    /// Without a TV, the grid's AirPlay button says how to connect one; the
    /// viewer shows its TV button only while a TV is connected.
    @MainActor
    func testWithoutATVTheButtonSaysHowToConnectOne() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:3"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00001"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        let button = app.buttons["tv.button"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the grid's TV button")
        // (An item in the Duo's column has no value.)
        if app.barColumn == nil { XCTAssertEqual(button.value as? String, "not connected") }
        button.tap()
        let help = app.descendants(matching: .any)["tv.help"]
        XCTAssertTrue(help.waitForExistence(timeout: 5), "how to connect a TV")
        XCTAssertTrue(app.staticTexts["Show on your TV"].exists)
        // Away from the popover: it closes. (From the Duo's column the help
        // is a sheet, with Done.)
        let away = app.otherElements["PopoverDismissRegion"]
        if app.barColumn != nil {
            app.buttons["tv.help.done"].firstMatch.tap()
        } else if away.exists {
            away.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        }
        XCTAssertTrue(help.waitForNonExistence(timeout: 5), "the help closes")

        tile.tap()
        XCTAssertTrue(app.buttons["viewer.share"].waitForExistence(timeout: 10), "the viewer opens")
        let s = try waitFor(app, "the viewer") { $0.viewerStem == "DSC00001" }
        XCTAssertEqual(s.tvAvailable, false)
        XCTAssertEqual(s.tvOn, true, "photos go to a TV once one connects")
        XCTAssertEqual(s.tvPresenting, false)
        XCTAssertFalse(app.buttons["tv.button"].exists, "no TV button in the viewer without a TV")
    }

    /// Zooming and panning on the phone: the TV is told what part of the
    /// photo shows (the TV picture itself is checked on a device).
    @MainActor
    func testTheTVFollowsZoomAndPan() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "demo"]
        app.launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00101"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30))
        tile.tap()
        let image = app.descendants(matching: .any)["viewer.image"]
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        _ = try waitFor(app, "at fit") { $0.tvViewport == [0, 0, 1, 1] && $0.tvViewportPhoto == "dsc00101" }

        image.doubleTap()
        let zoomed = try waitFor(app, "zoomed in") {
            ($0.viewerZoomPercent ?? 0) >= 99 && ($0.tvViewport?[2] ?? 1) < 0.9
        }
        let before = try XCTUnwrap(zoomed.tvViewport)
        // Drag the photo right: the part shown moves left.
        let from = image.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: image.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
        let moved = try waitFor(app, "panned") { ($0.tvViewport?[0] ?? before[0]) < before[0] - 0.01 }
        XCTAssertEqual(moved.tvViewport?[2] ?? 0, before[2], accuracy: 0.01, "same zoom")

        image.doubleTap()
        _ = try waitFor(app, "back at fit") { $0.tvViewport == [0, 0, 1, 1] }
    }
}
