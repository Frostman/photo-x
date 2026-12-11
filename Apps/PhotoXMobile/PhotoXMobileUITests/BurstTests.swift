import XCTest

/// Bursts in the grid and the viewer, on a fixture whose photos come in
/// bursts (repeating: single, 4, single, 3 and 2 back to back, single).
final class BurstTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureBursts", "YES"] + extra
        app.launch()
        return app
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testTheGridMarksBursts() throws {
        let app = launch()
        let stats = app.descendants(matching: .any)["shoot.stats"]
        XCTAssertTrue(stats.waitForExistence(timeout: 20), "shoot never opened")
        XCTAssertTrue(stats.label.contains("6 bursts"), stats.label)
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00002"].label.contains("burst frame 1 of 4"))
        XCTAssertTrue(app.descendants(matching: .any)["grid.tile.DSC00010"].label.contains("burst frame 1 of 2"),
                      "the second of two bursts in a row starts its own count")
        XCTAssertFalse(app.descendants(matching: .any)["grid.tile.DSC00001"].label.contains("burst"))
        shot(app, "bursts-grid")
    }

    @MainActor
    func testTheViewerShowsTheBurstPositionAndCommandArrowsJump() throws {
        let app = launch()
        let tile = app.descendants(matching: .any)["grid.tile.DSC00003"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let position = app.descendants(matching: .any)["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        XCTAssertTrue(position.label.contains("burst frame 2 of 4"), position.label)
        shot(app, "bursts-viewer")
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        // ⌘→: the next burst's first frame (DSC00007).
        app.typeKey(.rightArrow, modifierFlags: .command)
        let info = app.descendants(matching: .any)["viewer.info"]
        XCTAssertTrue(NSPredicate(format: "label BEGINSWITH 'DSC00007'").evaluate(with: info) || {
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'DSC00007'"), object: info)], timeout: 5)
            return info.label.hasPrefix("DSC00007")
        }(), info.label)
        app.typeKey(.leftArrow, modifierFlags: .command)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'DSC00002'"), object: info)], timeout: 5), .completed, info.label)
    }
}
