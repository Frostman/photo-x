import XCTest

/// The grid's folder chip opens the folder card and what's in the folder.
final class FolderInfoTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testTheFolderChipShowsThePathAndContents() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:24", "-PhotoXFixtureBursts", "YES"]
        app.launch()
        let chip = app.buttons["location.chip"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "the grid's folder chip is a button")
        let snapshot = app.descendants(matching: .any)["test.snapshot"].firstMatch
        let model = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(snapshot.value as? String).utf8)) as? [String: Any]
        let photos = try XCTUnwrap(model?["photoCount"] as? Int)
        chip.tap()
        let path = app.descendants(matching: .any)["folderInfo.path"].firstMatch
        XCTAssertTrue(path.waitForExistence(timeout: 5), "no folder card")
        XCTAssertFalse(path.label.isEmpty)
        attach(app, "folder-info-open")
        let space = app.descendants(matching: .any)["folderInfo.space"].firstMatch
        XCTAssertTrue(space.label.contains("free of"), "space: \(space.label)")
        let ratings = app.descendants(matching: .any)["folderInfo.ratings"].firstMatch
        XCTAssertTrue(ratings.label.contains("Saved as .xmp"), ratings.label)
        let count = app.descendants(matching: .any)["folderInfo.photos"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5), "no photo count row")
        XCTAssertTrue(count.label.contains(photos.formatted()), "the model's \(photos) photos: \(count.label)")
        let copy = app.buttons["folderInfo.copyPath"].firstMatch
        XCTAssertTrue(copy.exists, "no Copy Path button")
        copy.tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Copied'"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 1.5), .completed, "Copy says it copied: \(copy.label)")
        // The raw path is the last section: scroll down to it.
        let full = app.descendants(matching: .any)["folderInfo.fullPath"].firstMatch
        let list = app.collectionViews.firstMatch
        for _ in 0 ..< 8 where !full.exists { list.swipeUp() }
        XCTAssertTrue(full.waitForExistence(timeout: 5), "no raw path")
        XCTAssertTrue(full.label.hasPrefix("/"), full.label)
        let done = app.buttons["Done"].firstMatch
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "the sheet didn't close")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "back to the grid")
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
