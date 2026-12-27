import Foundation
import Testing
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import Synchronization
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

    /// No quiet seconds: these tests look at what shows after them.
    func app(_ f: Folders, writeFS: any SidecarFileSystem = LocalFileSystem()) -> AppModel {
        AppModel(writeFS: writeFS, journalURL: f.journal, labsURL: nil, cardTestURL: nil, reconnectQuiet: .zero)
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

    /// The start screen's demo card: shown the first time (the key is new,
    /// so existing users see it too), retired by opening a folder, and it
    /// stays retired after a relaunch; every window shares it.
    @Test func theDemoCardShowsOnceForEveryone() async throws {
        let f = try folders()
        defer { f.remove() }
        let name = "PhotoXDemoCard-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let app = AppModel(journalURL: f.journal, labsURL: nil, cardTestURL: nil, defaults: defaults)
        #expect(!app.demoCardDone)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        #expect(app.demoCardDone, "opening a folder retires it, in every window")
        _ = two
        let relaunched = AppModel(journalURL: f.journal, labsURL: nil, cardTestURL: nil, defaults: defaults)
        #expect(relaunched.demoCardDone, "still retired after a relaunch")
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
        #expect(two.unsavedElsewhere.first?.openElsewhere == true, "it's open in the other window, which owns it")

        app.discardWindow("window-1")
        await waitUntil { one.screen == .start(message: nil) }
        #expect(app.window(for: "window-1") !== one, "a closed window's model is gone")
        #expect(two.unsavedElsewhere.map(\.count) == [1])
        #expect(two.unsavedElsewhere.first?.openElsewhere == false, "its window closed: Try again belongs here now")
        #expect(try PendingScoresJournal(url: f.journal).records.count == 1)

        // Writable again: Try again from the other window saves it.
        fs.pulled = false
        two.retryUnsaved()
        await waitUntil(seconds: 30) { two.unsavedElsewhere.isEmpty }
        #expect(try await rating(f.a, "DSC00001") == "4")
    }

    /// The card is pulled with a score unsaved, the frame is reshot under the
    /// same name, the card comes back while the app stays open: Try again
    /// writes nothing (the photo's file changed), and opening the folder
    /// again shows the new photo's own score, with the old one listed for
    /// the user and the photo blocked until it's settled. A tap on another
    /// reshot frame from the screen's older index isn't written either.
    @Test func aReshotFrameDoesntGetTheOldPhotosScore() async throws {
        let f = try folders()
        defer { f.remove() }
        let fs = CardTestModelTests.PullableFileSystem()
        let app = app(f, writeFS: fs)
        let one = app.window(for: "window-1")
        await one.open(f.a)
        fs.pulled = true
        #expect(await one.score(.setRating(Rating(4)!), photo: "dsc00001"))
        await waitUntil { one.photoNeedsAttention("dsc00001") }

        // Reshot: another photo, another size, under the same name.
        try Data("PhotoX test ARW, reshot".utf8).write(to: f.a.appending(path: "DSC00001.ARW"))
        fs.pulled = false
        await app.queue.retryWaiting()   // Try again
        await app.queue.idle()
        #expect(try await rating(f.a, "DSC00001") == nil, "Try again wrote nothing")
        guard case .failed(.notTheSamePhoto, _)? = one.status("dsc00001") else { Issue.record("expected another photo"); return }

        // Another frame reshot; tapped from the index the screen still shows.
        try Data("PhotoX test ARW, reshot too".utf8).write(to: f.a.appending(path: "DSC00002.ARW"))
        #expect(await one.score(.setRating(Rating(3)!), photo: "dsc00002"))
        await app.queue.idle()
        #expect(try await rating(f.a, "DSC00002") == nil, "not written onto the reshot frame")

        await one.open(f.a)
        await app.queue.idle()
        #expect(try await rating(f.a, "DSC00001") == nil, "nothing written")
        guard case .shoot(let shoot) = one.screen else { Issue.record("expected a shoot"); return }
        #expect(shoot.strayChanges.map(\.location.sidecarName) == ["DSC00001.xmp", "DSC00002.xmp"])
        await waitUntil { one.status("dsc00001") == nil }
        #expect(one.currentScore("dsc00001") == .none, "the new photo's own score")
        #expect(await !one.score(.setRating(Rating(2)!), photo: "dsc00001"), "blocked until the old change is settled")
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

    /// Lists through the local file system; the listing of the held folder
    /// waits until `release()`.
    final class HoldingFileSystem: FileSystem {
        let local = LocalFileSystem()
        private let held = Mutex<URL?>(nil)
        private let gate = DispatchSemaphore(value: 0)
        func hold(_ folder: URL) { held.withLock { $0 = folder } }
        func release() {
            held.withLock { $0 = nil }
            gate.signal()
        }
        func names(in folder: URL) throws(FileSystemError) -> [String] {
            if held.withLock({ $0 == folder }) { gate.wait() }
            return try local.names(in: folder)
        }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try local.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try local.read(file, offset: offset, length: length)
        }
    }

    /// A folder picked while another is being opened, and refused (it's open
    /// in another window): the folder that was being opened is no longer,
    /// so its unsaved scores show on the start screen again.
    @Test func aRefusedOpenDoesntHideTheUnsavedScoresOfTheFolderItReplaced() async throws {
        let f = try folders()
        defer { f.remove() }
        let reads = HoldingFileSystem()
        let writes = CardTestModelTests.PullableFileSystem()
        let app = AppModel(fileSystem: reads, writeFS: writes, journalURL: f.journal, labsURL: nil, cardTestURL: nil, reconnectQuiet: .zero)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        // A score in B that can't be saved (the card is out), B closed.
        await two.open(f.b)
        writes.pulled = true
        #expect(await two.score(.setRating(Rating(4)!), photo: "dsc00001"))
        await waitUntil { two.photoNeedsAttention("dsc00001") }
        two.close()
        #expect(two.unsavedElsewhere.map(\.name) == [f.b.lastPathComponent])
        await one.open(f.a)

        // B is being opened again (its listing hangs), then A is picked.
        reads.hold(f.b)
        let opening = Task { await two.open(f.b) }
        await waitUntil { if case .indexing = two.screen { true } else { false } }
        await two.open(f.a)
        #expect(two.screen == .start(message: "\(f.a.lastPathComponent) is open in another window."))
        #expect(two.unsavedElsewhere.map(\.name) == [f.b.lastPathComponent], "B's unsaved score shows again")
        reads.release()
        await opening.value
    }

    /// Writes through the local file system; while held, the next write
    /// waits until `release()` (a card or share that stopped answering).
    final class HeldWrites: SidecarFileSystem {
        let base = LocalFileSystem()
        private let held = Mutex(false)
        private let gate = DispatchSemaphore(value: 0)
        func hold() { held.withLock { $0 = true } }
        func release() {
            held.withLock { $0 = false }
            gate.signal()
        }
        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try base.read(file, offset: offset, length: length)
        }
        func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try base.volumeIdentity(of: folder) }
        func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
            if held.withLock({ $0 }) { gate.wait() }
            return try base.withFolder(folder, on: volume, body)
        }
    }

    /// A write the card, drive or share doesn't answer: it and the scores
    /// waiting behind it count as unsaved (in other windows too), it isn't
    /// a failure, and Export waits saying why. All clears once it lands.
    @Test func aSlowWriteAndTheScoresBehindItAreShown() async throws {
        let f = try folders()
        defer { f.remove() }
        let writes = HeldWrites()
        let app = AppModel(writeFS: writes, journalURL: f.journal, labsURL: nil, cardTestURL: nil, slowWritesAfter: .milliseconds(100),
                           reconnectQuiet: .zero)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        one.openExport()
        let export = try #require(one.export)
        writes.hold()
        #expect(await one.score(.setRating(Rating(5)!), photo: "dsc00001"))
        #expect(await one.score(.setRating(Rating(3)!), photo: "dsc00002"))
        await waitUntil { if case .slow? = one.status("dsc00001") { true } else { false } }
        guard case .shoot(let shoot) = one.screen else { Issue.record("expected a shoot"); return }
        #expect(shoot.problems == 1, "the slow write")
        #expect(one.unsavedCount == 2, "and the score waiting behind it")
        #expect(one.unsavedBanner?.state == .waiting, "amber: it's tried again by itself")
        #expect(one.saveSummary == SaveSummary(state: .waiting, count: 2))
        #expect(!one.photoNeedsAttention("dsc00001"), "slow isn't failed")
        #expect(export.blocked == ExportModel.notAnswering)
        #expect(two.unsavedElsewhere.map(\.count) == [2] && two.unsavedElsewhere.first?.stuck == true)
        let entry = try #require(two.unsavedElsewhere.first)
        #expect(!entry.needsChoice, "nothing to choose: they wait for the card, drive or share")
        #expect(!UnsavedElsewhereBanner.line(entry).contains("see why"))
        var closed = entry
        closed.openElsewhere = false
        #expect(UnsavedElsewhereBanner.line(closed) == "2 scores in \(f.a.lastPathComponent) wait for a card, drive or share that isn’t answering. PhotoX tries again by itself; if it’s connected and this stays, open the folder again.")
        // B shows only what belongs to B (owner, 2026-12-26): A's scores
        // show in A's window, and on the start screen once A is closed.
        #expect(two.unsavedCount == 0)
        #expect(two.unsavedBanner == nil)
        #expect(two.saveSummary == .saved)

        writes.release()
        await app.queue.idle()
        await waitUntil { one.unsavedCount == 0 && two.unsavedCount == 0 }
        #expect(export.blocked != ExportModel.notAnswering)
        #expect(try await rating(f.a, "DSC00001") == "5")
        #expect(try await rating(f.a, "DSC00002") == "3")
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

    // MARK: One export per target

    func emptyFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "WindowsTests-target-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Chooses `target` on `window`'s Export page and waits for its read.
    func choose(_ target: URL, on window: WindowModel) async throws -> ExportModel {
        if window.export == nil { window.openExport() }
        let export = try #require(window.export)
        export.choose(target)
        await waitUntil { export.sidecars != nil && !export.scanning && (export.listing != nil || export.targetProblem != nil || export.sameFolder) }
        return export
    }

    @Test func anExportIntoAFolderOpenInAnotherWindowIsRefused() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        let export = try await choose(f.a, on: two)
        #expect(export.targetProblem == "\(f.a.lastPathComponent) is open in another window.")
        #expect(export.blocked == "Choose another folder.")
    }

    @Test func anExportTargetIsUsedByOneExportAndOpensNowhereElse() async throws {
        let f = try folders()
        let target = try emptyFolder()
        let link = FileManager.default.temporaryDirectory.appending(path: "WindowsTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { f.remove(); try? FileManager.default.removeItem(at: target); try? FileManager.default.removeItem(at: link) }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2"), three = app.window(for: "window-3")
        await one.open(f.a)
        await two.open(f.b)
        let first = try await choose(target, on: one)
        #expect(first.targetProblem == nil && first.listing != nil)

        let busy = "\(target.lastPathComponent) is the target of an export in another window."
        #expect(try await choose(target, on: two).targetProblem == busy)
        #expect(try await choose(link, on: two).targetProblem == "\(link.lastPathComponent) is the target of an export in another window.",
                "the same folder by another path")
        await three.open(target)
        #expect(three.screen == .start(message: busy))

        // The first page closes: the target is free again.
        one.closeExport()
        let second = try await choose(target, on: two)
        #expect(second.targetProblem == nil && second.listing != nil)
    }

    /// A target refused as another path to a folder in use isn't held:
    /// the folder's own window can close and open it again.
    @Test func aTargetRefusedByAnotherPathIsntHeld() async throws {
        let f = try folders()
        let link = FileManager.default.temporaryDirectory.appending(path: "WindowsTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.a)
        defer { f.remove(); try? FileManager.default.removeItem(at: link) }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        let export = try await choose(link, on: two)
        #expect(export.targetProblem == "\(link.lastPathComponent) is open in another window.")
        #expect(app.holder(of: link) == nil)

        one.close()
        await one.open(f.a)
        #expect(isShoot(one, f.a))
    }

    /// A window's Export target is let go when the window opens another
    /// folder or is closed for good.
    @Test func anExportTargetIsLetGoWithItsWindow() async throws {
        let f = try folders()
        let target = try emptyFolder()
        defer { f.remove(); try? FileManager.default.removeItem(at: target) }
        let app = app(f)
        let one = app.window(for: "window-1")
        await one.open(f.a)
        _ = try await choose(target, on: one)
        #expect(app.holder(of: target) === one)
        await one.open(f.b)
        #expect(app.holder(of: target) == nil)

        _ = try await choose(target, on: one)
        #expect(app.holder(of: target) === one)
        app.discardWindow("window-1")
        await waitUntil { app.holder(of: target) == nil }
    }

    @Test func photosTakesOneExportAtATime() async throws {
        let f = try folders()
        defer { f.remove() }
        let app = app(f)
        let one = app.window(for: "window-1"), two = app.window(for: "window-2")
        await one.open(f.a)
        await two.open(f.b)
        two.openExport()
        let export = try #require(two.export)
        export.destination = .photos
        #expect(one.beginAddingToPhotos())
        #expect(export.blocked == "Another window is adding photos to Photos. Export when it’s done.")
        #expect(!two.beginAddingToPhotos())
        one.endAddingToPhotos()
        #expect(export.blocked != "Another window is adding photos to Photos. Export when it’s done.")
        #expect(two.beginAddingToPhotos())
        two.endAddingToPhotos()
    }

    func waitUntil(seconds: Int = 10, _ condition: () -> Bool) async {
        for _ in 0 ..< seconds * 40 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }
}
