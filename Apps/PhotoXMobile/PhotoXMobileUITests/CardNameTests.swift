import XCTest

/// A card's name on its folder page: typed, picked from the list, removed,
/// reordered, and gone once the camera formats the card (a new ID).
final class CardNameTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private struct Snapshot: Decodable {
        var folderName: String?
        var photoCount: Int?
    }

    /// Made-up volume IDs: the card, and the same card after a format.
    private let id = "11111111-2222-3333-8444-555555555555", formatted = "66666666-7777-3888-9999-AAAAAAAAAAAA"

    @MainActor
    private func launch(_ id: String, keep: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "card", "-PhotoXCardID", id] + (keep ? ["-PhotoXKeepCardNames", "YES"] : [])
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func waitForName(_ app: XCUIApplication, _ name: String, line: UInt = #line) throws {
        let snapshot = element(app, "test.snapshot")
        XCTAssertTrue(snapshot.waitForExistence(timeout: 20), line: line)
        var last: String?
        for _ in 0 ..< 60 {
            last = try JSONDecoder().decode(Snapshot.self, from: Data(try XCTUnwrap(snapshot.value as? String).utf8)).folderName
            if last == name { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("\(name), not \(last ?? "nothing")", line: line)
    }

    /// The names in the list, from the top.
    @MainActor
    private func list(_ app: XCUIApplication) -> [String] {
        (0 ..< 5).map { element(app, "folderInfo.names.\($0)") }.prefix { $0.exists }.map(\.label)
    }

    @MainActor
    private func type(_ app: XCUIApplication, _ name: String) {
        let clear = element(app, "folderInfo.cardName.clear"), field = element(app, "folderInfo.cardName")
        if clear.exists { clear.tap() }
        field.tap()
        field.typeText(name + "\n")
    }

    /// The page's own button: the keyboard's key is "done".
    @MainActor
    private func done(_ app: XCUIApplication) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Done'")).firstMatch }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "\(name)-\(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "")"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testNamingACard() throws {
        var app = launch(id)
        try waitForName(app, "Untitled")
        element(app, "location.chip").tap()
        let field = element(app, "folderInfo.cardName")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "folderInfo.names.0").exists, "no names yet")
        shot(app, "card-name-empty")

        type(app, "Card 1")
        try waitForName(app, "Card 1")
        XCTAssertTrue(element(app, "folderInfo.names.0").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "folderInfo.names.0").isSelected)
        type(app, "Card 2")
        try waitForName(app, "Card 2")
        type(app, "Backup")
        try waitForName(app, "Backup")
        XCTAssertEqual(list(app), ["Card 1", "Card 2", "Backup"])

        // Tap one to use it.
        element(app, "folderInfo.names.0").tap()
        try waitForName(app, "Card 1")
        XCTAssertEqual(field.value as? String, "Card 1")
        shot(app, "card-name-list")

        // Backup to the top, by its handle.
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertEqual(handles.count, 3)
        handles.element(boundBy: 2).press(forDuration: 0.6, thenDragTo: element(app, "folderInfo.names.0"))
        for _ in 0 ..< 20 where list(app).first != "Backup" { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertEqual(list(app), ["Backup", "Card 1", "Card 2"])

        // Off the list: the card that has it keeps it.
        element(app, "folderInfo.names.1.remove").tap()
        for _ in 0 ..< 20 where list(app).count != 2 { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertEqual(list(app), ["Backup", "Card 2"])
        try waitForName(app, "Card 1")
        element(app, "folderInfo.names.1").tap()
        try waitForName(app, "Card 2")
        done(app).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "location.chip").label.contains("Card 2"), element(app, "location.chip").label)
        shot(app, "card-name-grid")

        // Kept over a relaunch; not once it's formatted, but the list stays.
        app.terminate()
        app = launch(id, keep: true)
        try waitForName(app, "Card 2")
        app.terminate()
        app = launch(formatted, keep: true)
        try waitForName(app, "Untitled")
        element(app, "location.chip").tap()
        XCTAssertTrue(element(app, "folderInfo.names.1").waitForExistence(timeout: 5))
        XCTAssertEqual(list(app), ["Backup", "Card 2"])
        shot(app, "card-name-formatted")
        element(app, "folderInfo.names.1").tap()
        try waitForName(app, "Card 2")
        // ✕ in the field: no name.
        element(app, "folderInfo.cardName.clear").tap()
        try waitForName(app, "Untitled")
        element(app, "folderInfo.names.1").tap()
        try waitForName(app, "Card 2")
        app.terminate()
        app = launch(id, keep: true)
        try waitForName(app, "Untitled")
    }

    /// With names there, the rest of the page still works; a folder that
    /// isn't on a card has no name to give.
    @MainActor
    func testThePageAroundIt() throws {
        var app = launch(id)
        try waitForName(app, "Untitled")
        element(app, "location.chip").tap()
        XCTAssertTrue(element(app, "folderInfo.cardName").waitForExistence(timeout: 5))
        type(app, "Card 1")
        try waitForName(app, "Card 1")
        let list = app.collectionViews.firstMatch, row = element(app, "folderInfo.folder.1")
        for _ in 0 ..< 6 where !(row.exists && row.isHittable) { list.swipeUp() }
        shot(app, "card-name-page")
        let toggle = app.switches["folderInfo.byFolder"].firstMatch
        for _ in 0 ..< 4 where !(toggle.exists && toggle.isHittable) { list.swipeDown() }
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1", "the switch still works")
        for _ in 0 ..< 6 where !(row.exists && row.isHittable) { list.swipeUp() }
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "a tap on a folder still goes there")
        // Typed without Return: not saved by scrolling, but by Done.
        element(app, "location.chip").tap()
        let field = element(app, "folderInfo.cardName")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        element(app, "folderInfo.cardName.clear").tap()
        field.tap()
        field.typeText("Card 9")
        list.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        try waitForName(app, "Untitled")
        done(app).tap()
        try waitForName(app, "Card 9")
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:5"]
        app.launch()
        XCTAssertTrue(element(app, "shoot.stats").waitForExistence(timeout: 20))
        element(app, "location.chip").tap()
        XCTAssertTrue(element(app, "folderInfo.photos").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "folderInfo.cardName").exists)
    }
}
