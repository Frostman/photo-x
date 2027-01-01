import XCTest

extension XCUIApplication {
    /// The side of the iPhone Duo's column of toolbar items, as the app
    /// reports it ("leading", "trailing"; nil: none). There the grid's and
    /// viewer's buttons are the system's items, which carry no
    /// accessibility value, so value checks are for PhotoX's own buttons.
    @MainActor var barColumn: String? {
        let e = descendants(matching: .any)["test.snapshot"].firstMatch
        guard e.waitForExistence(timeout: 5), let json = e.value as? String,
              let fields = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        return fields["barColumn"] as? String
    }
}

/// The grid's "…" menu, and Zen from it or from the viewer's Details.
extension XCUIApplication {
    @MainActor private func element(_ id: String) -> XCUIElement { descendants(matching: .any)[id].firstMatch }

    /// Opens the grid's "…" and taps the item `id` ("grid.settings", "grid.zen").
    @MainActor func tapGridMenu(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let more = element("grid.more")
        XCTAssertTrue(more.waitForExistence(timeout: 30), "the grid's …", file: file, line: line)
        more.tap()
        let item = element(id)
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(id) in the … menu", file: file, line: line)
        item.tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "the … menu closes", file: file, line: line)
    }

    /// Switches Zen in the viewer's Details, and closes them again.
    @MainActor func tapZenInDetails(file: StaticString = #filePath, line: UInt = #line) {
        element("viewer.details").tap()
        let zen = element("details.zenToggle")
        XCTAssertTrue(zen.waitForExistence(timeout: 5), "Zen in Details", file: file, line: line)
        zen.tap()
        element("viewer.details").tap()
        XCTAssertTrue(element("details.panel").waitForNonExistence(timeout: 5), "Details closed", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.5)
    }
}
