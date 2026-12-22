import XCTest

/// The start screen's Settings button and the holiday theme (snow on the
/// start screen, the holiday icon; 1 December – 7 January). UI tests run
/// outside the season unless they pin the day (`-PhotoXToday`); only then
/// may the app icon change.
final class HolidayTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var screen: String
        var holidaySnow: Bool
        var holidaySeason: Bool
        var appIcon: String?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any).matching(identifier: "test.snapshot").firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    private func waitFor(_ app: XCUIApplication, _ what: String, timeout: TimeInterval = 10,
                         _ ok: (Snapshot) -> Bool) throws -> Snapshot {
        let end = Date().addingTimeInterval(timeout)
        var last = try snapshot(app)
        while !ok(last), Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            last = try snapshot(app)
        }
        XCTAssertTrue(ok(last), "\(what): \(last)")
        return last
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "\(name)-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// iOS's own message after the icon changes ("You have changed the icon
    /// for …"): waits for it and taps OK. It may come from the app or from
    /// the system, so both are checked.
    @MainActor
    private func confirmIconMessage(_ app: XCUIApplication, _ what: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let predicate = NSPredicate(format: "label CONTAINS[c] 'changed the icon'")
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            for source in [app, springboard] {
                let alert = source.alerts.firstMatch
                if alert.exists, alert.staticTexts.containing(predicate).firstMatch.exists || alert.label.localizedCaseInsensitiveContains("changed the icon") {
                    alert.buttons.firstMatch.tap()
                    return
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("no icon message (\(what))")
    }

    /// Whatever an earlier run left, the icon ends at the holiday one (with
    /// iOS's message if it changes).
    @MainActor
    private func holidayIcon(_ app: XCUIApplication) throws -> Snapshot {
        let s = try waitFor(app, "season") { $0.holidaySeason }
        guard s.appIcon != "AppIconHoliday" else { return s }
        confirmIconMessage(app, "the holiday icon at launch")
        return try waitFor(app, "holiday icon") { $0.appIcon == "AppIconHoliday" }
    }

    /// Outside the season: the gear opens Settings, which has no Holiday
    /// section, and the start screen has no snow.
    @MainActor
    func testTheStartScreensGearOpensSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        let gear = element(app, "start.settings")
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "Settings button on the start screen")
        XCTAssertTrue(gear.isHittable)
        let s = try snapshot(app)
        XCTAssertEqual(s.screen, "start")
        XCTAssertFalse(s.holidaySeason)
        XCTAssertFalse(s.holidaySnow)

        gear.tap()
        XCTAssertTrue(app.switches["settings.leftHanded"].waitForExistence(timeout: 5), "Settings opened")
        XCTAssertFalse(app.switches["settings.holiday.snow"].exists, "no Holiday section outside the season")
        XCTAssertFalse(app.switches["settings.holiday.icon"].exists)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.switches["settings.leftHanded"].waitForNonExistence(timeout: 5), "Settings closed")
        XCTAssertTrue(app.buttons["start.openFolder"].exists)
    }

    /// In December: snow and the holiday icon (with iOS's message), both
    /// on by default; each switch in Settings → Holiday turns its part off,
    /// the icon at once (with the message again).
    @MainActor
    func testDecemberBringsSnowAndTheIconAndBothTurnOff() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXToday", "2026-12-10"]
        app.launch()
        var s = try holidayIcon(app)
        XCTAssertTrue(s.holidaySnow, "snow on the start screen")
        XCTAssertTrue(element(app, "start.openFolder").isHittable, "the snow doesn't get in the way")
        screenshot(app, "holiday-start")

        element(app, "start.settings").tap()
        let snow = app.switches["settings.holiday.snow"], icon = app.switches["settings.holiday.icon"]
        XCTAssertTrue(snow.waitForExistence(timeout: 5), "Holiday section in season")
        XCTAssertEqual(snow.value as? String, "1")
        XCTAssertEqual(icon.value as? String, "1")
        screenshot(app, "holiday-settings")

        snow.switches.firstMatch.tap()
        _ = try waitFor(app, "snow off") { !$0.holidaySnow }
        icon.switches.firstMatch.tap()
        confirmIconMessage(app, "the usual icon back")
        _ = try waitFor(app, "usual icon") { $0.appIcon == nil }
        XCTAssertEqual(snow.value as? String, "0")
        XCTAssertEqual(icon.value as? String, "0")

        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(snow.waitForNonExistence(timeout: 5))
        XCTAssertFalse(try snapshot(app).holidaySnow, "no snow once it's off")
    }

    /// After 7 January the first visit to the start screen puts the usual
    /// icon back (with iOS's message), and the snow and the Holiday section
    /// are gone.
    @MainActor
    func testTheUsualIconComesBackAfterTheSeason() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXToday", "2026-12-10"]
        app.launch()
        _ = try holidayIcon(app)
        app.terminate()

        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXToday", "2027-01-08"]
        app.launch()
        confirmIconMessage(app, "the usual icon back after the season")
        let s = try waitFor(app, "usual icon") { $0.appIcon == nil }
        XCTAssertFalse(s.holidaySeason)
        XCTAssertFalse(s.holidaySnow)
        element(app, "start.settings").tap()
        XCTAssertTrue(app.switches["settings.leftHanded"].waitForExistence(timeout: 5), "Settings opened")
        XCTAssertFalse(app.switches["settings.holiday.icon"].exists, "no Holiday section after the season")
    }

    /// With Settings over the start screen the icon waits: no message
    /// while it's open, then the message once it closes.
    @MainActor
    func testTheIconWaitsForTheSheetToClose() throws {
        let app = XCUIApplication()
        // Start from the usual icon.
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXToday", "2027-01-08"]
        app.launch()
        if try snapshot(app).appIcon != nil {
            confirmIconMessage(app, "the usual icon first")
            _ = try waitFor(app, "usual icon") { $0.appIcon == nil }
        }
        app.terminate()

        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXToday", "2026-12-10", "-PhotoXIconDelay", "6"]
        app.launch()
        let gear = element(app, "start.settings")
        XCTAssertTrue(gear.waitForExistence(timeout: 5))
        gear.tap()
        XCTAssertTrue(app.switches["settings.holiday.icon"].waitForExistence(timeout: 5), "Settings opened")
        // Well past the delay: still the usual icon, no message.
        RunLoop.current.run(until: Date().addingTimeInterval(9))
        XCTAssertNil(try snapshot(app).appIcon, "no change while Settings is open")
        XCTAssertFalse(app.alerts.firstMatch.exists, "no message over Settings")
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists,
                       "no message from iOS over Settings")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.switches["settings.holiday.icon"].waitForNonExistence(timeout: 5), "Settings closed")
        confirmIconMessage(app, "the holiday icon once Settings closes")
        _ = try waitFor(app, "holiday icon", timeout: 15) { $0.appIcon == "AppIconHoliday" }
    }
}
