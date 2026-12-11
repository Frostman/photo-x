import Foundation
import Testing
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
@testable import PhotoXMobile

/// Several windows: each with its own model, sharing one `AppModel`.
@MainActor
struct WindowsTests {
    struct Folders {
        let a: URL
        let b: URL
        let journal: URL

        func remove() {
            for url in [a, b, journal] { try? FileManager.default.removeItem(at: url) }
        }
    }

    func folders() throws -> Folders {
        let id = UUID().uuidString
        return Folders(a: try TestLaunch.makeSyntheticFolder(count: 3, folderName: "WindowsTests-A-\(id)"),
                       b: try TestLaunch.makeSyntheticFolder(count: 3, folderName: "WindowsTests-B-\(id)"),
                       journal: FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log"))
    }

    func app(_ f: Folders, writeFS: any SidecarFileSystem = LocalFileSystem()) -> AppModel {
        AppModel(writeFS: writeFS, journalURL: f.journal, labsURL: nil, cardTestURL: nil)
    }

    func rating(_ dir: URL, _ stem: String) async throws -> String? {
        let index = try await Indexer.index(dir, using: LocalFileSystem())
        return index.photos.first { $0.photo.stem == stem }?.sidecar.fields?.rating
    }

    @Test func eachWindowKeepsItsModel() throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let first = app.window(for: "window-1")
        #expect(app.window(for: "window-1") === first)
        #expect(app.window(for: "window-2") !== first)
    }

    /// Two windows, two folders with the same photo names: a score in one
    /// is written there and shown only there.
    @Test func twoWindowsScoreTheirOwnFolders() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        #expect(await one.score(.setRating(Rating(5)!), photo: "dsc00001"))
        #expect(await two.score(.setRating(Rating(2)!), photo: "dsc00002"))
        await app.queue.idle()

        #expect(try await rating(f.a, "DSC00001") == "5")
        #expect(try await rating(f.a, "DSC00002") == nil)
        #expect(try await rating(f.b, "DSC00001") == nil)
        #expect(try await rating(f.b, "DSC00002") == "2")
        #expect(one.currentScore("dsc00001") == Score(rating: Rating(5)!))
        #expect(one.currentScore("dsc00002") == .none, "the other window's change isn't shown here")
        #expect(two.currentScore("dsc00001") == .none)
        #expect(two.currentScore("dsc00002") == Score(rating: Rating(2)!))
    }

    /// Closing a window for good closes its shoot; a score it couldn't save
    /// stays unsaved and shows in the other window as another folder's.
    @Test func closingAWindowKeepsItsUnsavedScore() async throws {
        let f = try folders()
        defer { f.remove() }
        let fs = CardTestModelTests.PullableFileSystem()
        let app = app(f, writeFS: fs)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        fs.pulled = true
        #expect(await one.score(.setRating(Rating(4)!), photo: "dsc00001"))
        await waitUntil { one.photoNeedsAttention("dsc00001") }
        #expect(two.unsavedElsewhere.map(\.name) == [f.a.lastPathComponent])

        app.discardWindow("window-1")
        await waitUntil { one.screen == .start(message: nil) }
        #expect(app.window(for: "window-1") !== one, "a closed window's model is gone")
        #expect(two.unsavedElsewhere.map(\.count) == [1])
        #expect(try PendingScoresJournal(url: f.journal).records.count == 1)

        // Writable again: Try again from the other window saves it.
        fs.pulled = false
        two.retryUnsaved()
        await waitUntil(seconds: 30) { two.unsavedElsewhere.isEmpty }
        #expect(try await rating(f.a, "DSC00001") == "4")
    }

    @Test func aWindowSetAsideKeepsItsShoot() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1")
        await one.open(f.a)
        app.windowDisconnected("window-1")
        #expect(app.window(for: "window-1") === one)
        #expect(one.openFolder == f.a)
    }

    // MARK: One window per folder

    func isShoot(_ window: WindowModel, _ folder: URL) -> Bool {
        if case .shoot(let shoot) = window.screen { return shoot.folder == folder }
        return false
    }

    @Test func aFolderOpenInOneWindowIsRefusedInAnother() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.a)
        #expect(isShoot(one, f.a))
        #expect(two.screen == .start(message: "\(f.a.lastPathComponent) is open in another window."))
        #expect(two.openElsewhere == "window-1")

        // Closed there: it opens here.
        one.close()
        await two.open(f.a)
        #expect(isShoot(two, f.a) && two.openElsewhere == nil)
    }

    /// The same folder by another path (here a symbolic link) is the same
    /// folder: two windows would write the same sidecars.
    @Test func theSameFolderByAnotherPathIsRefused() async throws {
        let f = try folders()
        let link = FileManager.default.temporaryDirectory.appending(path: "WindowsTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.a)
        defer { f.remove(); try? FileManager.default.removeItem(at: link) }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(link)
        #expect(two.screen == .start(message: "\(link.lastPathComponent) is open in another window."))
        #expect(app.holder(of: link) == nil, "the refused window let go of its claim")
        #expect(isShoot(one, f.a))
    }

    @Test func twoPicksOfTheSameFolderAtOnceOpenItOnce() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        async let first: Void = one.open(f.a)
        async let second: Void = two.open(f.a)
        _ = await (first, second)
        #expect([isShoot(one, f.a), isShoot(two, f.a)].filter { $0 }.count == 1)
    }

    @Test func aFolderIsLetGoOnFailureAndWhenItsWindowCloses() async throws {
        let f = try folders()
        let empty = try TestLaunch.makeSyntheticFolder(count: 0, folderName: "WindowsTests-empty-\(UUID().uuidString)")
        defer { f.remove(); try? FileManager.default.removeItem(at: empty) }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(empty)
        #expect(app.holder(of: empty) == nil, "a folder that didn't open isn't held")

        await one.open(f.a)
        app.discardWindow("window-1")
        await waitUntil { app.holder(of: f.a) == nil }
        await two.open(f.a)
        #expect(isShoot(two, f.a))
    }

    func waitUntil(seconds: Int = 10, _ condition: () -> Bool) async {
        for _ in 0 ..< seconds * 40 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }
}
