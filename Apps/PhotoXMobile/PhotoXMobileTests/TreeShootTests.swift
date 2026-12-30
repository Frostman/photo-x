import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// A folder opened with its subfolders (`TestLaunch.makeTree`): the
/// question, dividers, folding, the Folders filter and saves.
@MainActor struct TreeShootTests {
    @MainActor final class Tree {
        let url: URL
        let journal: URL
        let app: AppModel
        let window: WindowModel

        init(own: Bool = false) throws {
            let id = UUID().uuidString
            url = try TestLaunch.makeTree(own: own, folderName: "TreeShootTests-\(id)")
            journal = FileManager.default.temporaryDirectory.appending(path: "TreeShootTests-\(id).log")
            app = AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
            window = app.window(for: "one")
        }

        isolated deinit {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: journal)
        }

        var shoot: WindowModel.Shoot {
            get throws {
                guard case .shoot(let shoot) = window.screen else { throw CancellationError() }
                return shoot
            }
        }
        /// `Day 1:30`: each part of the grid with its tiles.
        var sections: [String] { get throws { window.gridSections(of: try shoot).map { "\($0.group?.id ?? "-"):\($0.photos.count)" } } }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: path).path) }
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func question(_ window: WindowModel) -> FolderQuestion? {
        if case .indexing(let state) = window.screen { state.question } else { nil }
    }

    @Test func onlySubfoldersOpenWithDividers() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        #expect(try t.sections == ["Day 1:30", "Day 2/Sunset:8", "Day 10:12"])
        #expect(t.window.dividers.map(t.window.title) == ["Day 1", "Day 2 › Sunset", "Day 10"])
        #expect(t.window.shownName(try t.shoot.index.photos[30].photo) == "Sunset/DSC00001")
        #expect(try t.shoot.index.photos[30].score.rating.stars == 4)
    }

    @Test(arguments: [FolderChoice.thisFolder, .withSubfolders]) func asksAndRemembersForTryAgain(choice: FolderChoice) async throws {
        let t = try Tree(own: true)
        async let opening: Void = t.window.open(t.url)
        try await until { question(t.window) != nil }
        #expect(question(t.window) == FolderQuestion(own: 2, deeper: 50, folders: 3, isBig: false))
        t.window.answer(choice)
        await opening
        let photos = choice == .thisFolder ? 2 : 52
        #expect(try t.shoot.index.photos.count == photos)
        #expect(try t.sections == (choice == .thisFolder ? ["-:2"] : [":2", "Day 1:30", "Day 2/Sunset:8", "Day 10:12"]))
        if choice == .withSubfolders { #expect(t.window.title(t.window.dividers[0]) == t.url.lastPathComponent) }
        // Not asked again (it would wait here for ever).
        async let again: Void = t.window.reopen()
        try await until { question(t.window) != nil || (try? t.shoot.index.photos.count) == photos && t.window.screen != .start(message: nil) }
        #expect(question(t.window) == nil)
        await again
        #expect(try t.shoot.index.photos.count == photos)
        t.window.close()
    }

    /// Its own photos at once, without waiting for the look through the
    /// subfolders (here: the shares below answer slowly).
    @Test func thisFolderOnlyMeanwhile() async throws {
        let t = try Tree(own: true)
        let app = AppModel(fileSystem: SlowBelow(root: t.url), journalURL: t.journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
        let window = app.window(for: "one")
        async let opening: Void = window.open(t.url)
        try await until { if case .indexing(let state) = window.screen { state.looked.own == 2 } else { false } }
        #expect(question(window) == nil)
        await window.openThisFolderOnly()
        await opening
        guard case .shoot(let shoot) = window.screen else { Issue.record("\(window.screen)"); return }
        #expect(shoot.index.photos.count == 2 && shoot.index.tree == nil && question(window) == nil)
        window.close()
    }

    /// Cancel, or another folder, while it asks: nothing opens, nothing
    /// stays held.
    @Test func leavingTheQuestion() async throws {
        let t = try Tree(own: true), other = try Tree()
        async let opening: Void = t.window.open(t.url)
        try await until { question(t.window) != nil }
        t.window.answer(.cancel)
        await opening
        #expect(t.window.screen == .start(message: nil))
        async let again: Void = t.window.open(t.url)
        try await until { question(t.window) != nil }
        await t.window.open(other.url)
        await again
        #expect(t.window.openFolder == other.url)
        t.window.close()
        let two = t.app.window(for: "two")
        await two.open(t.url.appending(path: "Day 1", directoryHint: .isDirectory))
        #expect(two.openFolder != nil)
        two.close()
    }

    /// The window goes for good while it asks: nothing hangs.
    @Test func closingWhileItAsks() async throws {
        let t = try Tree(own: true)
        async let opening: Void = t.window.open(t.url)
        try await until { question(t.window) != nil }
        await t.window.closeForGood()
        await opening
        #expect(t.window.screen == .start(message: nil))
    }

    /// Another window takes a folder inside while it asks: refused, named.
    @Test func anotherWindowTakesAFolderMeanwhile() async throws {
        let t = try Tree(own: true)
        async let opening: Void = t.window.open(t.url)
        try await until { question(t.window) != nil }
        let two = t.app.window(for: "two")
        await two.open(t.url.appending(path: "Day 10", directoryHint: .isDirectory))
        #expect(two.openFolder != nil)
        t.window.answer(.withSubfolders)
        await opening
        #expect(t.window.screen == .start(message: "Day 10 is open in another window.") && t.window.openElsewhere == "two")
        two.close()
    }

    /// Left unsaved by an earlier session in one folder opened alone: there,
    /// and saved, when the whole tree is opened; and the reverse.
    @Test(arguments: [true, false]) func anEarlierSessionsRating(aloneFirst: Bool) async throws {
        let t = try Tree()
        let day = t.url.appending(path: "Day 10", directoryHint: .isDirectory)
        let photo = try #require(try await Indexer.index(day, using: LocalFileSystem()).photos.first)
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: day))
        // As the first way of opening it records it.
        let folder = aloneFirst ? day : ShootFolder.url("Day 10", in: t.url)
        let journal = t.url.deletingLastPathComponent().appending(path: "TreeShootTests-earlier-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: journal) }
        try PendingScoresJournal(url: journal).record(.rating(of: Score(rating: Rating(3)!)), at: SidecarLocation(folder: folder, volume: volume, stem: "DSC00001"),
                                                      photo: WindowModel.check(photo), baseline: .empty)
        let app = AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
        let window = app.window(for: "one")
        await window.open(aloneFirst ? t.url : day)
        await app.queue.idle()
        try await until { app.unsettled.isEmpty }
        #expect(window.currentScore(aloneFirst ? "Day 10/dsc00001" : "dsc00001").rating.stars == 3)
        #expect(t.exists("Day 10/DSC00001.xmp") && !t.exists("Day 1/DSC00001.xmp"))
        window.close()
    }

    /// A folder inside that can't be read: its waiting rating is counted,
    /// not called gone, and saved by Try Again.
    @Test func aFolderThatCantBeRead() async throws {
        let t = try Tree()
        let day = t.url.appending(path: "Day 10", directoryHint: .isDirectory)
        let photo = try #require(try await Indexer.index(day, using: LocalFileSystem()).photos.first)
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: day))
        try PendingScoresJournal(url: t.journal).record(.rating(of: Score(rating: Rating(3)!)), at: SidecarLocation(folder: day, volume: volume, stem: "DSC00001"),
                                                        photo: WindowModel.check(photo), baseline: .empty)
        func lock(_ mode: Int) { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: day.path) }
        lock(0)
        defer { lock(0o755) }
        let app = AppModel(journalURL: t.journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
        let window = app.window(for: "one")
        await window.open(t.url)
        guard case .shoot(let shoot) = window.screen else { Issue.record("\(window.screen)"); return }
        #expect(shoot.index.photos.count == 38 && shoot.index.withoutPhotos == ["Day 10"])
        #expect(window.waiting(in: "Day 10", of: shoot) == 1)
        #expect(shoot.strayChanges.isEmpty && shoot.unidentifiedChanges.isEmpty)
        #expect(CardText.leftOut(shoot.index, name: "") == "Day 10 (couldn’t be read)")
        lock(0o755)
        await window.reopen()
        try await until { app.unsettled.isEmpty && window.currentScore("Day 10/dsc00001").rating.stars == 3 }
        await app.queue.idle()
        #expect(t.exists("Day 10/DSC00001.xmp"))
        window.close()
    }

    /// Same names in every folder: each rating in its own.
    @Test func ratingsStayInTheirFolder() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        #expect(await t.window.score(.setRating(Rating(5)!), photo: "Day 10/dsc00001"))
        await t.app.queue.idle()
        #expect(t.exists("Day 10/DSC00001.xmp") && !t.exists("Day 1/DSC00001.xmp") && !t.exists("DSC00001.xmp"))
        #expect(t.window.currentScore("Day 2/Sunset/dsc00001").rating.stars == 4 && t.window.currentScore("Day 1/dsc00001") == .none)
        // A folder inside can't be opened by another window meanwhile.
        let two = t.app.window(for: "two")
        await two.open(t.url.appending(path: "Day 2/Sunset", directoryHint: .isDirectory))
        #expect(two.openElsewhere == "one")
    }

    /// Folding is only a view: what the filter shows, the viewer and Export
    /// have stays. Back from the viewer its folder is open.
    @Test func folding() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        t.window.folded = ["Day 1", "Day 10"]
        #expect(try t.sections == ["Day 1:0", "Day 2/Sunset:8", "Day 10:0"])
        #expect(try t.shoot.shownPhotos.count == 50)
        #expect(t.window.gridID(for: "Day 1/dsc00007") == "/Day 1" && t.window.gridID(for: "Day 2/Sunset/dsc00002") == "Day 2/Sunset/dsc00002")
        #expect(t.window.photo(atGridID: "/Day 10") == "Day 10/dsc00001")
        t.window.openViewer(at: "Day 2/Sunset/dsc00008", screenPixels: 500)
        t.window.viewer?.go(by: 1)
        #expect(t.window.viewer?.current.id == "Day 10/dsc00001", "on into the folded folder")
        t.window.closeViewer(at: "Day 10/dsc00001")
        #expect(t.window.folded == ["Day 1"])
        t.window.openExport()
        #expect(t.window.export?.photos.count == 50 && t.window.export?.folders == 3 && t.window.export?.collapsed == 1)
        t.window.closeExport()
        t.window.jump(to: t.window.dividers[0])
        #expect(t.window.folded.isEmpty && t.window.gridJump == "/Day 1")
    }

    @Test func theFoldersFilter() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        t.window.filter.toggle(folder: "Day 10")
        #expect(try t.sections == ["Day 10:12"] && t.shoot.filterCounts.folders == ["Day 1": 30, "Day 2/Sunset": 8, "Day 10": 12])
        t.window.openExport()
        #expect(t.window.export?.photos.count == 12 && t.window.export?.folders == 1, "only the picked folder's")
        t.window.closeExport()
        // Going to a folder it hides shows that again.
        t.window.jump(to: t.window.dividers[0])
        #expect(t.window.filter == .none && t.window.gridJump == "/Day 1")
        #expect(t.window.folderTitles(["Day 10", "Day 2/Sunset"]) == "Day 2 › Sunset, Day 10")
        t.window.filter = PhotoFilter(kinds: [.stars(4)])
        #expect(try t.sections == ["Day 2/Sunset:1"], "folders without a match have no divider")
        // Kept by Try Again.
        t.window.filter = PhotoFilter(folders: ["Day 10"])
        await t.window.reopen()
        #expect(try t.sections == ["Day 10:12"])
    }

    /// Rows start anew under each divider.
    @Test func whatStaysAtTheTop() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        // Day 1 has 30 photos: 4 across, Sunset's rows start at 1 and 5.
        #expect(t.window.rowStart(of: "Day 2/Sunset/dsc00007", columns: 4) == "Day 2/Sunset/dsc00005")
        #expect(t.window.rowStart(of: "/Day 10", columns: 4) == "/Day 10")
        t.window.filter = PhotoFilter(folders: ["Day 2/Sunset", "Day 10"])
        #expect(t.window.gridTop(afterFilterChangeFrom: .none, gridID: "Day 2/Sunset/dsc00007", columns: 4) == "Day 2/Sunset/dsc00005")
        #expect(t.window.gridTop(afterFilterChangeFrom: .none, gridID: "/Day 1", columns: 4) == "/Day 2/Sunset", "the next that shows something")
        #expect(t.window.gridTop(afterFilterChangeFrom: .none, gridID: "/Day 10", columns: 4) == "/Day 10")
        t.window.folded = ["Day 2/Sunset"]
        #expect(t.window.gridTop(afterFilterChangeFrom: .none, gridID: "Day 1/dsc00030", columns: 4) == "/Day 2/Sunset")
    }

    /// Collapse All turns into Expand All once every folder seen is folded.
    @Test func allFoldedFollowsWhatsSeen() async throws {
        let t = try Tree()
        await t.window.open(t.url)
        defer { t.window.close() }
        func allFolded() throws -> Bool { t.window.allFolded(t.window.dividers, of: try t.shoot) }
        #expect(try !allFolded())
        t.window.folded = ["Day 2/Sunset"]
        #expect(try !allFolded())
        t.window.filter = PhotoFilter(folders: ["Day 2/Sunset"])
        #expect(try allFolded(), "the only one there")
        t.window.filter = PhotoFilter(folders: ["Day 2/Sunset", "Day 10"])
        #expect(try !allFolded())
        t.window.filter = PhotoFilter(kinds: [.stars(5)])
        #expect(try t.shoot.shown.isEmpty && !allFolded(), "nothing there: every folder counts")
        t.window.filter = .none
        t.window.folded = ["Day 1", "Day 2/Sunset", "Day 10"]
        #expect(try allFolded())
    }

    /// A card has dividers only when asked for.
    @Test func aCardByFolder() async throws {
        let t = try Tree()
        let card = try TestLaunch.makeCard(folderName: "TreeShootTests-card-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: card) }
        await t.window.open(card)
        defer { t.window.close() }
        #expect(try t.sections == ["-:5"])
        let second = try t.shoot.groups[1]
        t.window.jump(to: second)
        #expect(t.window.gridJump == "DCIM/101MSDCF/dsc00001")
        t.window.byFolder = true
        #expect(try t.sections == ["DCIM/100MSDCF:3", "DCIM/101MSDCF:2"])
        t.window.folded = ["DCIM/100MSDCF"]
        t.window.byFolder = false
        #expect(try t.sections == ["-:5"] && t.window.folded.isEmpty)
        t.window.filter.toggle(folder: "DCIM/101MSDCF")
        #expect(try t.sections == ["-:2"], "the filter works without dividers")
    }
}

/// Folders below `root` list one after another, each taking its time.
private struct SlowBelow: FileSystem {
    let root: URL
    let base = LocalFileSystem()
    private func wait(_ folder: URL) { if folder.path != root.path, folder.lastPathComponent != "Day 1" { Thread.sleep(forTimeInterval: 1.5) } }
    func names(in folder: URL) throws(FileSystemError) -> [String] { wait(folder); return try base.names(in: folder) }
    func listing(in folder: URL) throws(FileSystemError) -> FolderListing { wait(folder); return try base.listing(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
}
