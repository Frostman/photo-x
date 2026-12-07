import XCTest

/// Mobile M1 step 0, spike 6: can XCUITest's `typeKey` reach the paths the
/// M1 input design uses? Sends keys to the input checks screen, with the key
/// area focused and then unfocused, and prints the key summary and log rows
/// (`PROBE-INPUT`). Fails only if no key arrives at all through any path;
/// which paths fire is the finding. Simulators only, never the Mac app or
/// the Tart VM.
final class InputChecksTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testTypeKeyReachesInputPaths() throws {
        let app = XCUIApplication()
        app.launch()
        let link = app.buttons["probe.input"]
        for _ in 0 ..< 40 where !(link.exists && link.isHittable) { app.swipeUp() }
        guard link.exists else { throw XCTSkip("input checks link not found") }
        link.tap()

        let keyArea = app.descendants(matching: .any)["input.keyArea"]
        XCTAssertTrue(keyArea.waitForExistence(timeout: 5), "key area missing")
        let keys = app.staticTexts["input.keys"]
        XCTAssertTrue(keys.waitForExistence(timeout: 5), "key summary missing")

        keyArea.tap()
        let focused = Self.count(keys.label)
        Self.typeAll(app)
        let afterFocused = Self.count(keys.label)
        print("PROBE-INPUT focused pass: \(afterFocused - focused) key events · \(keys.label)")

        app.buttons["input.unfocus"].tap()
        Self.typeAll(app)
        let afterUnfocused = Self.count(keys.label)
        print("PROBE-INPUT unfocused pass: \(afterUnfocused - afterFocused) key events · \(keys.label)")

        for text in app.staticTexts.allElementsBoundByIndex.map(\.label)
            where text.contains("UIKeyCommand") || text.contains("pressesBegan  ") || text.contains("menu bar  ")
            || text.contains("SwiftUI onKeyPress  ") || text.contains("SwiftUI .keyboardShortcut  ") {
            print("PROBE-INPUT \(text)")
        }
        XCTAssertGreaterThan(afterUnfocused, focused, "no key event reached the app through typeKey")
    }

    private static func typeAll(_ app: XCUIApplication) {
        app.typeKey("3", modifierFlags: [])
        app.typeKey("1", modifierFlags: .shift)
        app.typeKey("r", modifierFlags: [])
        app.typeKey("k", modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        sleep(1)
    }

    private static func count(_ label: String) -> Int {
        Int(label.split(separator: " ").first ?? "") ?? 0
    }
}
