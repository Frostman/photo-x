import XCTest

/// Launches the app with a synthetic fixture folder (no picker) and checks
/// both the model (test snapshot) and the visible start screen.
final class StartScreenTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var folderState: String
        var folderName: String?
        var fileCount: Int?
    }

    @MainActor
    private func snapshot(_ app: XCUIApplication) throws -> Snapshot {
        let element = app.descendants(matching: .any)["test.snapshot"]
        XCTAssertTrue(element.waitForExistence(timeout: 5), "test snapshot missing")
        let json = try XCTUnwrap(element.value as? String)
        return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    @MainActor
    func testFixtureFolderOpensWithoutPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12"]
        app.launch()

        let folder = app.staticTexts["start.folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "folder status missing")
        let listed = NSPredicate(format: "label CONTAINS %@", "24 files")
        expectation(for: listed, evaluatedWith: folder)
        waitForExpectations(timeout: 10)

        let s = try snapshot(app)
        XCTAssertEqual(s.folderState, "listed")
        XCTAssertEqual(s.folderName, "PhotoXFixture-synthetic")
        XCTAssertEqual(s.fileCount, 24)

        XCTAssertTrue(app.buttons["start.openFolder"].isHittable)
        XCTAssertTrue(app.staticTexts["start.version"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.name
        shot.name = "start-\(device)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testNoFixtureShowsEmptyStart() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["start.openFolder"].waitForExistence(timeout: 10))
        XCTAssertEqual(try snapshot(app).folderState, "none")
        XCTAssertFalse(app.staticTexts["start.folder"].exists)
    }
}
