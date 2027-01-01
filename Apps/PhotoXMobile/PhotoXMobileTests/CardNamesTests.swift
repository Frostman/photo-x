import Foundation
import PhotoXFiles
import Testing
@testable import PhotoXMobile

/// The user's names for cards: kept by ID, one card each, and a list to pick
/// from.
@MainActor struct CardNamesTests {
    /// Settings of its own, removed at the end.
    @MainActor final class Store {
        let suite = "CardNamesTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: suite)! }
        isolated deinit { defaults.removePersistentDomain(forName: suite) }
    }

    @Test func aNameIsKeptAndTakenAway() {
        let store = Store(), names = CardNames(defaults: store.defaults), id = UUID().uuidString
        #expect(names.list.isEmpty && names.name(id) == nil)
        names.set("  Card 1 ", for: id)
        #expect(names.name(id) == "Card 1" && names.list == ["Card 1"] && FolderName.of(name: id) == "Card 1")
        // After a relaunch too, before the card is read.
        FolderName.give(nil, to: id)
        let again = CardNames(defaults: store.defaults)
        #expect(again.name(id) == "Card 1" && again.list == ["Card 1"] && FolderName.of(name: id) == "Card 1")
        again.set("   ", for: id)
        #expect(again.name(id) == nil && again.list == ["Card 1"] && FolderName.of(name: id) == "Card")
        #expect(CardNames(defaults: store.defaults).cards.isEmpty)
        again.set(String(repeating: "a", count: 500), for: id)
        #expect(again.name(id)?.count == CardNames.longest)
    }

    /// After a format the card has a new ID: its name moves over.
    @Test func aNameBelongsToOneCard() {
        let store = Store(), names = CardNames(defaults: store.defaults)
        let old = UUID().uuidString, new = UUID().uuidString, other = UUID().uuidString
        names.set("Card 1", for: old)
        names.set("Card 2", for: other)
        names.set("card 1", for: new)
        #expect(names.cards == [new: "card 1", other: "Card 2"] && names.list == ["card 1", "Card 2"], "one name, as typed last")
        #expect(FolderName.of(name: old) == "Card" && FolderName.of(name: new) == "card 1")
    }

    @Test func theList() {
        let store = Store(), names = CardNames(defaults: store.defaults), id = UUID().uuidString
        for name in ["A", "B", "C"] { names.set(name, for: id) }
        #expect(names.list == ["A", "B", "C"] && names.cards == [id: "C"])
        names.move(from: [2], to: 0)
        #expect(CardNames(defaults: store.defaults).list == ["C", "A", "B"])
        names.remove("C")
        #expect(names.list == ["A", "B"] && names.name(id) == "C", "the card keeps it")
        names.set("C", for: id)
        #expect(names.list == ["A", "B"], "closing the page doesn't bring it back")
        #expect(CardNames(defaults: store.defaults).list == ["A", "B"])
    }

    /// The shoot open from the card is called by it at once, in every window;
    /// nothing on the card changes.
    @Test func theOpenShootFollows() async throws {
        let store = Store(), id = UUID().uuidString
        let card = try TestLaunch.makeCard(folderName: "CardNamesTests-\(id)")
        let journal = FileManager.default.temporaryDirectory.appending(path: "CardNamesTests-\(id).log")
        defer { for url in [card, journal] { try? FileManager.default.removeItem(at: url) } }
        FolderName.remember(["Untitled"], id: id, root: card.path)
        let app = AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil, defaults: store.defaults, reconnectQuiet: .zero)
        let whole = app.window(for: "one"), part = app.window(for: "two")
        let before = try FileManager.default.subpathsOfDirectory(atPath: card.path).sorted()
        func name(_ window: WindowModel) -> String? { if case .shoot(let shoot) = window.screen { shoot.folderName } else { nil } }
        await whole.open(card)
        defer { whole.close(); part.close() }
        #expect(name(whole) == "Untitled")
        app.nameCard(id, "Card 1")
        #expect(name(whole) == "Card 1")
        await whole.reopen()
        #expect(name(whole) == "Card 1")
        #expect(CardText.title(card.appending(path: "DCIM/100MSDCF", directoryHint: .isDirectory)) == "Card 1 › 100MSDCF")
        // Its name goes to another card.
        app.nameCard(UUID().uuidString, "Card 1")
        #expect(name(whole) == "Untitled")
        whole.close()
        // A folder on it keeps its own name; one opened under a given name too.
        await part.open(card.appending(path: "DCIM/100MSDCF", directoryHint: .isDirectory))
        app.nameCard(id, "Card 2")
        #expect(name(part) == "100MSDCF")
        part.close()
        await whole.open(card, displayName: "Given")
        app.nameCard(id, "Card 3")
        #expect(name(whole) == "Given")
        whole.close()
        // Named elsewhere while it opens: the newest name, whenever it lands.
        for _ in 0 ..< 5 {
            app.nameCard(id, "Before")
            async let opening: Void = whole.open(card)
            while name(whole) == nil, whole.screen == .start(message: nil) { await Task.yield() }
            app.nameCard(id, "Meanwhile")
            await opening
            #expect(name(whole) == "Meanwhile")
            whole.close()
        }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: card.path).sorted() == before)
    }
}
