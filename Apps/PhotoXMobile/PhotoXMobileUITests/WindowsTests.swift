import XCTest

/// Several windows (iPad): a second window can't open the folder the first
/// one has, and says where it is.
final class WindowsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// At the test's end, leaves the app so it closes the windows the test
    /// opened while they're still connected (`-PhotoXSecondWindow`): iPadOS
    /// brings them back hidden at the next launch, where the "Hidden
    /// Windows" pill covers the start screen, and can't close them then.
    @MainActor
    private func closeOtherWindowsAtTheEnd(_ app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        addTeardownBlock { [self] in
            guard app.state == .runningForeground else { return }
            XCUIDevice.shared.press(.home)
            _ = app.wait(for: .runningBackground, timeout: 10)
            Thread.sleep(forTimeInterval: 2)
            app.activate()
            let deadline = Date().addingTimeInterval(10)
            while windowSessions(app) != 1, Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
            XCTAssertEqual(windowSessions(app), 1, "the test's other windows didn't close")
        }
    }

    private struct Snapshot: Decodable { var windowSessions: Int? }

    @MainActor
    private func windowSessions(_ app: XCUIApplication) -> Int? {
        let element = app.descendants(matching: .any).matching(identifier: "test.snapshot").firstMatch
        guard element.waitForExistence(timeout: 5), let json = element.value as? String else { return nil }
        return (try? JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)))?.windowSessions
    }

    @MainActor
    func testASecondWindowCantOpenTheSameFolder() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "several windows: iPad")
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-PhotoXSecondWindow", "same"]
        app.launch()
        closeOtherWindowsAtTheEnd(app)

        let message = app.staticTexts["start.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 30), "the second window never tried the folder")
        XCTAssertTrue(message.label.contains("is open in another window"), message.label)
        let show = app.descendants(matching: .any)["start.showWindow"]
        XCTAssertTrue(show.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "second-window-refused"
        shot.lifetime = .keepAlways
        add(shot)

        // Show that window: the first window, with the shoot, comes forward.
        show.tap()
        XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 10), "the first window didn't come forward")
    }

    @MainActor
    func testTwoWindowsEachOpenTheirOwn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:6", "-PhotoXSecondWindow", "empty"]
        app.launch()
        closeOtherWindowsAtTheEnd(app)

        // The second window opens on the start screen; the first keeps its
        // shoot. Phones (the Duo too): only where the system offers windows.
        let second = app.descendants(matching: .any)["start.openFolder"]
        if UIDevice.current.userInterfaceIdiom != .pad {
            XCTAssertTrue(app.descendants(matching: .any)["shoot.stats"].waitForExistence(timeout: 30), "shoot never opened")
            if !second.waitForExistence(timeout: 10) { throw XCTSkip("the system shows one window here") }
        }
        XCTAssertTrue(second.waitForExistence(timeout: 30), "no second window")
        XCTAssertFalse(app.staticTexts["start.message"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "two-windows"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
