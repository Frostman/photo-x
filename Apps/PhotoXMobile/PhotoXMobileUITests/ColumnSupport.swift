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
