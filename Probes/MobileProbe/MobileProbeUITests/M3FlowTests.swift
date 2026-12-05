import XCTest

/// M3 on a simulator: the suspend test across a trip to the Home Screen,
/// and whether the system accepts the background read task here (the
/// outcome is printed; refusal on a simulator is allowed). Needs photos in
/// the app's Documents/SampleSubset (debug seed hook); skips without them.
final class M3FlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testSuspendAndBackgroundRead() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PROBE_SEED_FOLDER"] = "SampleSubset"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        guard app.buttons["probe.folder.0.viewer"].waitForExistence(timeout: 10) else {
            throw XCTSkip("no seeded folder in this simulator")
        }
        let link = app.buttons["probe.m3"]
        // Saved folders pile up across simulator runs: allow a long list.
        for _ in 0 ..< 40 where !(link.exists && link.isHittable) { app.swipeUp() }
        link.tap()
        let status = app.staticTexts["m3.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "M3 screen never appeared")

        // Suspend test: leave for a few seconds and come back.
        app.buttons["m3.suspend"].tap()
        XCTAssertTrue(wait(status, contains: "go to the Home Screen", timeout: 10), status.label)
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        XCTAssertTrue(wait(status, contains: "Suspend test: came back", timeout: 15), status.label)
        let summary = app.staticTexts["m3.summary"]
        for _ in 0 ..< 8 where !(summary.exists && summary.isHittable) { app.swipeUp() }
        XCTAssertTrue(summary.exists, "Recorded section not found")
        print("M3-UI \(summary.label)")
        XCTAssertTrue(summary.label.contains("same handle ok"), summary.label)
        XCTAssertTrue(summary.label.contains("fresh read ok"), summary.label)

        // Background read test: whatever the simulator says, it must finish
        // and say so (Close stops a run that started).
        for _ in 0 ..< 8 where !status.isHittable { app.swipeDown() }
        app.buttons["m3.continued"].tap()
        let finished = wait(status, contains: "Background read test: ", timeout: 20, excluding: "opening")
        print("M3-UI continued: \(status.label)")
        if status.label.contains("(2 min)") {
            app.buttons["m3.stop"].tap()
            XCTAssertTrue(wait(status, contains: "Background read test: stopped", timeout: 15), status.label)
        } else {
            XCTAssertTrue(finished, status.label)
        }
    }

    private func wait(_ e: XCUIElement, contains text: String, timeout: TimeInterval, excluding: String? = nil) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if e.exists, e.label.contains(text), excluding.map({ !e.label.contains($0) }) ?? true { return true }
            usleep(250_000)
        }
        return false
    }
}
