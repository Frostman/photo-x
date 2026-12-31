import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXLabs
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// A camera card opened as one shoot (`TestLaunch.makeCard`, a copy in the
/// app's temp folder): two camera folders whose photos share names.
@MainActor struct CardShootTests {
    @MainActor final class Card {
        let url: URL
        let journal: URL

        init(locked: Bool = false) throws {
            let id = UUID().uuidString
            url = try TestLaunch.makeCard(lockedFolder: locked, folderName: "CardShootTests-\(id)")
            journal = FileManager.default.temporaryDirectory.appending(path: "CardShootTests-\(id).log")
        }

        isolated deinit {
            unlock()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: journal)
        }

        func folder(_ name: String) -> URL { url.appending(path: "DCIM/\(name)", directoryHint: .isDirectory) }
        func lock(_ name: String = "102MSDCF") throws { try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder(name).path) }
        func unlock(_ name: String = "102MSDCF") { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder(name).path) }

        /// Gives a photo a capture time, as a camera does: an earlier change
        /// is matched to it for certain, not listed for the user to decide.
        func date(_ name: String, _ stem: String) throws {
            for ext in ["ARW", "HIF"] { try FileManager.default.removeItem(at: folder(name).appending(path: "\(stem).\(ext)")) }
            try TestLaunch.burstJPEG(seconds: 5, sequence: 0).write(to: folder(name).appending(path: "\(stem).JPG"))
        }

        /// The stars in a photo's sidecar as it's on disk (nil: no sidecar).
        func stars(_ photo: String) async throws -> Int? {
            let parts = photo.split(separator: "/").map(String.init)
            let index = try await Indexer.index(folder(parts[0]), using: LocalFileSystem())
            let found = try #require(index.photos.first { $0.photo.stem == parts[1] })
            guard FileManager.default.fileExists(atPath: folder(parts[0]).appending(path: found.photo.sidecarName).path) else { return nil }
            return found.score.rating.stars
        }

        /// Every file on the card with its bytes, but the locked folder's.
        func files() throws -> [String: Data] {
            var out: [String: Data] = [:]
            for path in try FileManager.default.subpathsOfDirectory(atPath: url.path) {
                let file = url.appending(path: path)
                if !file.hasDirectoryPath, let data = try? Data(contentsOf: file) { out[path] = data }
            }
            return out
        }
    }

    func app(_ card: Card, writeFS: (any SidecarFileSystem)? = nil, cardTestURL: URL? = nil) -> AppModel {
        // No quiet seconds: these tests look at what shows after them.
        AppModel(writeFS: writeFS, journalURL: card.journal, labsURL: nil, cardTestURL: cardTestURL, serversURL: nil, reconnectQuiet: .zero)
    }

    func open(_ card: Card, in window: WindowModel) async throws -> WindowModel.Shoot {
        await window.open(card.url)
        return try shoot(window)
    }

    func shoot(_ window: WindowModel) throws -> WindowModel.Shoot {
        guard case .shoot(let shoot) = window.screen else {
            Issue.record("not open: \(window.screen)")
            throw CancellationError()
        }
        return shoot
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func id(_ folder: String, _ stem: String) -> String { Photo.id(folder: "DCIM/\(folder)", stem: stem) }

    @Test func aCardOpensAsOneShootInTheCamerasOrder() async throws {
        let card = try Card()
        let window = app(card).window(for: "one")
        let shoot = try await open(card, in: window)
        defer { window.close() }
        #expect(shoot.index.photos.map { window.shownName($0.photo) }
            == ["100/DSC00001", "100/DSC00002", "100/DSC00003", "101/DSC00001", "101/DSC00002"])
        #expect(shoot.score(Self.id("101MSDCF", "DSC00001")).rating.stars == 2 && shoot.score(Self.id("100MSDCF", "DSC00001")) == .none)
        let contents = try #require(shoot.index.card)
        #expect(CardText.leftOut(contents) == "1 other folder")
        #expect(window.openPhotoFolder?.lastPathComponent == "100MSDCF")
    }

    /// Each twin's rating goes to its own folder's sidecar, and nothing else
    /// on the card changes.
    @Test func twinsAreRatedEachInItsOwnFolder() async throws {
        let card = try Card()
        let app = app(card)
        let window = app.window(for: "one")
        _ = try await open(card, in: window)
        defer { window.close() }
        let before = try card.files()
        #expect(await window.score(.setRating(Rating(5)!), photo: Self.id("100MSDCF", "DSC00001")))
        #expect(await window.score(.setRating(Rating(1)!), photo: Self.id("101MSDCF", "DSC00002")))
        await app.queue.idle()
        #expect(try await card.stars("100MSDCF/DSC00001") == 5)
        #expect(try await card.stars("101MSDCF/DSC00001") == 2, "its namesake keeps its own")
        #expect(try await card.stars("100MSDCF/DSC00002") == nil)
        #expect(try await card.stars("101MSDCF/DSC00002") == 1)
        #expect(window.currentScore(Self.id("101MSDCF", "DSC00001")).rating.stars == 2)
        let after = try card.files()
        #expect(Set(after.keys).subtracting(before.keys) == ["DCIM/100MSDCF/DSC00001.xmp", "DCIM/101MSDCF/DSC00002.xmp"])
        for (path, data) in before { #expect(after[path] == data, "\(path)") }

        // The filter tells them apart too.
        window.filter = PhotoFilter(kinds: [.stars(5)])
        #expect(try shoot(window).shownPhotos.map(\.id) == [Self.id("100MSDCF", "DSC00001")])
    }

    /// A sidecar changed outside PhotoX: asked about for that photo, named
    /// with its folder, and answered there.
    @Test func aConflictIsTheRightTwins() async throws {
        let card = try Card()
        let app = app(card)
        let window = app.window(for: "one")
        _ = try await open(card, in: window)
        defer { window.close() }
        let twin = Self.id("101MSDCF", "DSC00001")
        try Data(sidecarText(rating: "3", label: nil).utf8).write(to: card.folder("101MSDCF").appending(path: "DSC00001.xmp"))
        #expect(await window.score(.setRating(Rating(5)!), photo: twin))
        try await until { window.photoNeedsAttention(twin) }
        let status = try shoot(window).statuses
        #expect(status.count == 1)
        guard case .changedElsewhere(let onDisk, _) = status[twin] else { Issue.record("\(status)"); return }
        let location = try #require(try shoot(window).statusLocations[twin])
        #expect(window.shownName(at: location) == "101/DSC00001")
        #expect(try await card.stars("101MSDCF/DSC00001") == 3, "nothing written")
        window.resolve(twin, .writeMine(onDisk: onDisk))
        try await until { (try? shoot(window).statuses.isEmpty) == true }
        #expect(try await card.stars("101MSDCF/DSC00001") == 5)
        #expect(try await card.stars("100MSDCF/DSC00001") == nil)
    }

    /// Rated in one camera folder opened by itself, then in the whole card,
    /// and the other way round: one sidecar, never two ideas of it.
    @Test func aFolderAloneAndTheWholeCardAgree() async throws {
        let card = try Card()
        let app = app(card)
        let window = app.window(for: "one")
        await window.open(card.folder("101MSDCF"))
        #expect(await window.score(.setRating(Rating(4)!), photo: "dsc00002"))
        await app.queue.idle()
        window.close()
        _ = try await open(card, in: window)
        let id = Self.id("101MSDCF", "DSC00002")
        #expect(window.currentScore(id).rating.stars == 4)
        #expect(await window.score(.setRating(Rating(3)!), photo: id))
        await app.queue.idle()
        window.close()
        await window.open(card.folder("101MSDCF"))
        #expect(window.currentScore("dsc00002").rating.stars == 3)
        #expect(app.unsettled.isEmpty)
        window.close()
    }

    /// Two windows never write the same sidecars: a card and one of its
    /// camera folders can't both be open, whichever is first.
    @Test func aCardAndItsFolderNeverOpenTwice() async throws {
        let card = try Card()
        let app = app(card)
        let one = app.window(for: "one"), two = app.window(for: "two")
        _ = try await open(card, in: one)
        await two.open(card.folder("100MSDCF"))
        #expect(two.openElsewhere == "one")
        one.close()
        await two.open(card.folder("100MSDCF"))
        #expect(two.openFolder != nil && two.openElsewhere == nil, "let go with the card")
        await one.open(card.url)
        #expect(one.openFolder == nil && one.openElsewhere == "two")
        // Not held by the refused open: another window has the rest.
        let three = app.window(for: "three")
        await three.open(card.folder("101MSDCF"))
        #expect(three.openFolder != nil)
        two.close()
        three.close()
    }

    /// A camera folder that can't be read: the rest opens, ratings waiting
    /// there are counted and never called gone or offered to discard, and
    /// Try Again shows its photos and saves them.
    @Test func aFolderThatCantBeReadKeepsItsWaitingRatings() async throws {
        let card = try Card()
        let last = card.folder("102MSDCF")
        try FileManager.default.createDirectory(at: last, withIntermediateDirectories: true)
        try TestLaunch.burstJPEG(seconds: 5, sequence: 0).write(to: last.appending(path: "DSC00001.JPG"))
        // Unsaved since an earlier session, for a photo there.
        let photo = try #require(try await Indexer.index(last, using: LocalFileSystem()).photos.first)
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: last))
        try PendingScoresJournal(url: card.journal).record(.rating(of: Score(rating: Rating(4)!)),
                                                           at: SidecarLocation(folder: last, volume: volume, stem: "DSC00001"),
                                                           photo: WindowModel.check(photo), baseline: .empty)
        try card.lock()

        let app = app(card)
        let window = app.window(for: "one")
        let opened = try await open(card, in: window)
        defer { window.close() }
        #expect(opened.index.photos.count == 5 && opened.index.card?.unreadable == ["DCIM/102MSDCF"])
        try await until { window.waiting(in: "DCIM/102MSDCF", of: opened) == 1 }
        var now = try shoot(window)
        #expect(now.strayChanges.isEmpty && now.unidentifiedChanges.isEmpty && now.waitingForUnreadable.isEmpty)
        #expect(CardText.notes([("102MSDCF", true, 1)])
            == ["102MSDCF couldn’t be read, so what’s in it isn’t shown. 1 unsaved rating waits there."])

        // Still locked: the same again, nothing lost.
        window.filter = PhotoFilter(kinds: [.stars(2)])
        await window.reopen()
        #expect(try PendingScoresJournal(url: card.journal).records.count == 1)
        #expect(window.filter == PhotoFilter(kinds: [.stars(2)]), "the filter stays")

        card.unlock()
        await window.reopen()
        now = try shoot(window)
        #expect(now.index.photos.count == 6 && now.index.card?.unreadable == [])
        await app.queue.idle()
        let id = Self.id("102MSDCF", "DSC00001")
        #expect(window.currentScore(id).rating.stars == 4)
        #expect(try await card.stars("102MSDCF/DSC00001") == 4)
        try await until { window.waiting(in: "DCIM/102MSDCF", of: now) == 0 }
    }

    /// Export from a card: photos of every camera folder, into one folder,
    /// twins told apart by the capture time or listed with their folders.
    @Test func exportsFromEveryCameraFolder() async throws {
        let card = try Card()
        for (folder, seconds) in [("100MSDCF", 5.0), ("101MSDCF", 65.0)] {
            for name in ["DSC00001.ARW", "DSC00001.HIF"] { try FileManager.default.removeItem(at: card.folder(folder).appending(path: name)) }
            try TestLaunch.burstJPEG(seconds: seconds, sequence: 0).write(to: card.folder(folder).appending(path: "DSC00001.JPG"))
        }
        let app = app(card)
        let window = app.window(for: "one")
        _ = try await open(card, in: window)
        defer { window.close() }
        #expect(await window.score(.setRating(Rating(5)!), photo: Self.id("100MSDCF", "DSC00001")))
        await app.queue.idle()
        let before = try card.files()
        window.openExport()
        let page = try #require(window.export)
        let target = FileManager.default.temporaryDirectory.appending(path: "CardShootTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }
        #expect(page.notIncluded == "1 other folder")
        page.choose(target)
        try await until { page.sidecars != nil && page.check != nil }
        // Only the photos without a capture time still clash.
        #expect(page.check?.sameNamed == ["100/DSC00002", "101/DSC00002"], "\(String(describing: page.check?.sameNamed))")
        page.askToConfirm()
        page.start(.skip)
        try await until { page.isDone }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: target.path))
        #expect(names == ["DSC00001-100005.JPG", "DSC00001-100005.xmp", "DSC00001-100105.JPG", "DSC00001-100105.xmp", "DSC00003.ARW", "DSC00003.HIF"], "\(names.sorted())")
        // Each with its own folder's rating.
        let copies = try await Indexer.index(target, using: LocalFileSystem()).photos
        #expect(copies.prefix(2).map(\.score.rating.stars) == [5, 2])
        #expect(try card.files() == before, "nothing on the card changed")
        window.closeExport()
        // Nowhere on the card may it export to.
        window.openExport()
        let again = try #require(window.export)
        again.choose(card.folder("Keepers"))
        try await until { again.sameFolder }
        window.closeExport()
    }

    /// Every name exists in both folders, in a burst each: whatever is done
    /// to one photo, its twin never changes, also once it's opened again.
    @Test func nothingDoneToOneTwinTouchesTheOther() async throws {
        let card = try Card()
        for folder in ["100MSDCF", "101MSDCF"] {
            for file in try FileManager.default.contentsOfDirectory(at: card.folder(folder), includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: file) }
            for i in 1 ... 4 {
                try TestLaunch.burstJPEG(seconds: Double(i) * 0.2, sequence: i).write(to: card.folder(folder).appending(path: "DSC0000\(i).JPG"))
            }
        }
        let fs = CardTestModelTests.PullableFileSystem()
        let app = app(card, writeFS: fs)
        let window = app.window(for: "one")
        #expect(try await open(card, in: window).bursts.ranges == [0 ..< 4, 4 ..< 8])
        func a(_ i: Int) -> String { Self.id("100MSDCF", "DSC0000\(i)") }
        func b(_ i: Int) -> String { Self.id("101MSDCF", "DSC0000\(i)") }

        // Burst: only its own frames.
        #expect(await window.rejectRest(of: a(2)) == 3)
        #expect((1 ... 4).map { window.currentScore(a($0)).isRejected } == [true, false, true, true])
        #expect((1 ... 4).allSatisfy { window.currentScore(b($0)) == .none })
        // The filter hides one, not its twin.
        window.filter = PhotoFilter(kinds: [.unrated])
        #expect(try shoot(window).shownPhotos.map(\.id) == [a(2), b(1), b(2), b(3), b(4)])
        window.filter = .none
        await app.queue.idle()

        // Neither can be saved; one is discarded, the other waits and lands.
        fs.pulled = true
        #expect(await window.score(.setRating(Rating(5)!), photo: a(2)))
        #expect(await window.score(.setRating(Rating(3)!), photo: b(2)))
        try await until { window.photoNeedsAttention(a(2)) && window.photoNeedsAttention(b(2)) }
        window.resolve(a(2), .discardChange)
        try await until { (try? shoot(window).pending[a(2)]?.isEmpty ?? true) == true && window.currentScore(a(2)) == .none }
        #expect(window.currentScore(b(2)).rating.stars == 3)
        fs.pulled = false
        await app.queue.retryWaiting()
        try await until { app.unsettled.isEmpty }

        // As it's on disk, read afresh.
        await window.reopen()
        #expect((1 ... 4).map { window.currentScore(a($0)).isRejected } == [true, false, true, true] && window.currentScore(a(2)) == .none)
        #expect((1 ... 4).map { window.currentScore(b($0)).rating.stars } == [0, 3, 0, 0])
        #expect(try await card.stars("100MSDCF/DSC00002") ?? 0 == 0)
        #expect(try await card.stars("101MSDCF/DSC00002") == 3)
        window.close()
    }

    /// Rated while the card was out, then the other way of opening it: the
    /// change is there, and saved once.
    @Test(arguments: [true, false]) func aWaitingRatingIsThereBothWays(aloneFirst: Bool) async throws {
        let card = try Card()
        try card.date("101MSDCF", "DSC00002")
        let fs = CardTestModelTests.PullableFileSystem()
        let app = app(card, writeFS: fs)
        let window = app.window(for: "one")
        let alone = card.folder("101MSDCF"), inCard = Self.id("101MSDCF", "DSC00002")
        await window.open(aloneFirst ? alone : card.url)
        fs.pulled = true
        let id = aloneFirst ? "dsc00002" : inCard
        #expect(await window.score(.setRating(Rating(4)!), photo: id))
        try await until { window.photoNeedsAttention(id) }
        window.close()
        fs.pulled = false
        await window.open(aloneFirst ? card.url : alone)
        let other = aloneFirst ? inCard : "dsc00002"
        try await until { window.currentScore(other).rating.stars == 4 && app.unsettled.isEmpty }
        #expect(try await card.stars("101MSDCF/DSC00002") == 4)
        #expect(try await card.stars("100MSDCF/DSC00002") == nil)
        window.close()
    }

    /// Closing right after a tap: it lands in its camera folder.
    @Test func closingAtOnceSaves() async throws {
        let card = try Card()
        let app = app(card)
        let window = app.window(for: "one")
        _ = try await open(card, in: window)
        #expect(await window.score(.setRating(Rating(5)!), photo: Self.id("101MSDCF", "DSC00002")))
        window.close()
        await app.queue.idle()
        #expect(try await card.stars("101MSDCF/DSC00002") == 5)
    }

    /// Rated now, and its folder can't be read when the card is opened
    /// again: counted too, not offered to be discarded, and saved later.
    @Test func thisSessionsRatingInAFolderThatWentAway() async throws {
        let card = try Card()
        defer { card.unlock("101MSDCF") }
        let app = app(card)
        let window = app.window(for: "one")
        try card.date("101MSDCF", "DSC00002")
        _ = try await open(card, in: window)
        let id = Self.id("101MSDCF", "DSC00002")
        try card.lock("101MSDCF")
        #expect(await window.score(.setRating(Rating(3)!), photo: id))
        try await until { window.photoNeedsAttention(id) }
        await window.reopen()
        let now = try shoot(window)
        #expect(now.index.card?.unreadable == ["DCIM/101MSDCF"] && now.index.photos.count == 3)
        #expect(window.waiting(in: "DCIM/101MSDCF", of: now) == 1)
        let location = try #require(app.unsettled.keys.first)
        #expect(now.isWithoutPhotos(location))
        #expect(!now.isWithoutPhotos(now.sidecarLocation(of: now.index.photos[0].photo, on: location.volume)))
        card.unlock("101MSDCF")
        await window.reopen()
        await app.queue.retryWaiting()
        try await until { app.unsettled.isEmpty }
        #expect(try await card.stars("101MSDCF/DSC00002") == 3)
        window.close()
    }

    /// A camera folder with nothing in it now: ratings waiting for it are
    /// said, and never called gone.
    @Test func anEmptyFolderKeepsItsWaitingRatings() async throws {
        let card = try Card()
        let empty = card.folder("102MSDCF")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: empty))
        let time = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 5)
        try PendingScoresJournal(url: card.journal).record(.rating(of: Score(rating: Rating(4)!)),
                                                           at: SidecarLocation(folder: empty, volume: volume, stem: "DSC00001"),
                                                           photo: PhotoCheck(captureTime: time, imageSize: 999), baseline: .empty)
        let window = app(card).window(for: "one")
        let now = try await open(card, in: window)
        defer { window.close() }
        #expect(now.index.card?.empty == ["DCIM/102MSDCF"])
        #expect(window.waiting(in: "DCIM/102MSDCF", of: now) == 1, "said from the start")
        #expect(now.strayChanges.isEmpty && now.unidentifiedChanges.isEmpty)
        #expect(try PendingScoresJournal(url: card.journal).records.count == 1)
    }

    /// Not a card after all, or none of it readable: nothing stays held,
    /// another window can have its folders.
    @Test func whatDoesntOpenIsLetGo() async throws {
        let card = try Card()
        defer { for folder in ["100MSDCF", "101MSDCF"] { card.unlock(folder) } }
        let app = app(card)
        let one = app.window(for: "one"), two = app.window(for: "two")
        for folder in ["100MSDCF", "101MSDCF"] { try card.lock(folder) }
        await one.open(card.url)
        guard case .start(let message?) = one.screen else { Issue.record("\(one.screen)"); return }
        #expect(message.hasPrefix("Couldn’t open"))
        for folder in ["100MSDCF", "101MSDCF"] { card.unlock(folder) }
        await two.open(card.folder("101MSDCF"))
        #expect(two.openFolder != nil)
        two.close()

        let phone = card.url.appending(path: "Phone", directoryHint: .isDirectory), its = phone.appending(path: "DCIM/100APPLE", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: its, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: its.appending(path: "IMG_0001.JPG"))
        // A phone's isn't a card: its folders open with dividers.
        await one.open(phone)
        #expect(try shoot(one).index.card == nil && shoot(one).index.tree?.folders == ["DCIM/100APPLE"])
        one.close()
        try FileManager.default.removeItem(at: its.appending(path: "IMG_0001.JPG"))
        await one.open(phone)
        #expect(one.screen == .start(message: "No photos or videos on Phone yet."))
        try Data("x".utf8).write(to: its.appending(path: "IMG_0001.JPG"))
        await two.open(its)
        #expect(two.openFolder != nil)
        two.close()
    }

    /// The other window has the second camera folder, by another path: the
    /// card doesn't open, and the message names that folder.
    @Test func aFolderHeldByAnotherPathIsNamed() async throws {
        let card = try Card()
        let link = FileManager.default.temporaryDirectory.appending(path: "CardShootTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: card.folder("101MSDCF"))
        defer { try? FileManager.default.removeItem(at: link) }
        let app = app(card)
        let one = app.window(for: "one"), two = app.window(for: "two")
        await two.open(link)
        #expect(two.openFolder != nil)
        await one.open(card.url)
        #expect(one.screen == .start(message: "101MSDCF is open in another window.") && one.openElsewhere == "two")
        two.close()
        await one.open(card.url)
        #expect(one.openFolder != nil)
        one.close()
    }

    /// A Labs card test of one camera folder, not restored yet: its photos
    /// can't be rated through the whole card either.
    @Test func anUnrestoredCardTestHoldsInTheWholeCard() async throws {
        let card = try Card()
        let saved = FileManager.default.temporaryDirectory.appending(path: "CardShootTests-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: saved) }
        let folder = card.folder("101MSDCF")
        let tested = try #require(try await Indexer.index(folder, using: LocalFileSystem()).photos.first)
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: folder))
        try CardTestStore(url: saved).save(CardTestRecord(started: .now, folder: folder, volume: volume, entries: [
            tested.photo.sidecarName: .init(original: "2", photo: WindowModel.check(tested)),
        ]))
        let window = app(card, cardTestURL: saved).window(for: "one")
        _ = try await open(card, in: window)
        defer { window.close() }
        #expect(window.scoringBlocked(Self.id("101MSDCF", "DSC00001"))?.contains("Labs card test") == true)
        #expect(window.scoringBlocked(Self.id("100MSDCF", "DSC00001")) == nil, "its twin isn't in the test")
        #expect(window.scoringBlocked(Self.id("101MSDCF", "DSC00002")) == nil)
    }

    /// Export never writes on the open card: its top, a camera folder, a
    /// deeper one, or any of them by another path.
    @Test func exportRefusesTheWholeCard() async throws {
        let card = try Card()
        let deeper = card.folder("Keepers").appending(path: "A/B", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deeper, withIntermediateDirectories: true)
        let link = FileManager.default.temporaryDirectory.appending(path: "CardShootTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: card.url)
        defer { try? FileManager.default.removeItem(at: link) }
        let window = app(card).window(for: "one")
        _ = try await open(card, in: window)
        defer { window.close() }
        let before = try card.files()
        for target in [card.url, card.folder("100MSDCF"), deeper, link, link.appending(path: "DCIM/101MSDCF", directoryHint: .isDirectory)] {
            window.openExport()
            let page = try #require(window.export)
            page.choose(target)
            try await until { page.sidecars != nil && !page.scanning }
            #expect(page.sameFolder, "\(target.path)")
            #expect(throws: (any Error).self) { try LocalFileSystem().withExportFolder(target, from: card.url) { _ in } }
            window.closeExport()
        }
        #expect(try card.files() == before)
    }

    /// iOS mounts a card in a folder named by its ID: never shown.
    @Test func aCardIsCalledByItsNameNotItsID() async throws {
        let card = try Card(), id = UUID().uuidString
        let mount = FileManager.default.temporaryDirectory.appending(path: id, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: mount) }
        try FileManager.default.copyItem(at: card.url, to: mount)
        FolderName.remember([id, "Untitled"], root: mount.path)
        let window = app(card).window(for: "one")
        await window.open(mount)
        defer { window.close() }
        let shoot = try self.shoot(window)
        #expect(shoot.folderName == "Untitled" && shoot.index.card != nil)
        #expect(CardText.title(mount.appending(path: "DCIM/100MSDCF", directoryHint: .isDirectory)) == "Untitled › 100MSDCF")
        // Opened again it's named anew; a name it was given stays.
        FolderName.remember(["WEDDING"], root: mount.path)
        await window.reopen()
        #expect(try self.shoot(window).folderName == "WEDDING")
        await window.open(mount, displayName: "Card A")
        FolderName.remember(["Untitled"], root: mount.path)
        await window.reopen()
        #expect(try self.shoot(window).folderName == "Card A")
    }

    @Test func aFolderNotOpenIsNamedWithItsCard() {
        func title(_ path: String) -> String { CardText.title(URL(filePath: path, directoryHint: .isDirectory)) }
        #expect(title("/a/Untitled/DCIM/100MSDCF") == "Untitled › 100MSDCF")
        #expect(title("/a/Untitled/PRIVATE/M4ROOT/CLIP") == "Untitled › Videos")
        #expect(title("/a/Holiday") == "Holiday")
        #expect(title("/a/Holiday/100MSDCF") == "100MSDCF")
    }

    @Test func whatIsLeftOutInWords() {
        #expect(CardText.notes([("100MSDCF", false, 0)]).isEmpty)
        #expect(CardText.notes([("100MSDCF", false, 3)]) == ["100MSDCF has nothing in it now. 3 unsaved ratings wait there."])
        var card = CardContents()
        #expect(CardText.leftOut(card) == nil)
        (card.loosePhotos, card.unreadable) = (3, ["DCIM/102MSDCF", "M4ROOT/CLIP"])
        #expect(CardText.leftOut(card) == "102MSDCF and videos (couldn’t be read), 3 photos outside the camera’s folders")
        // Many: said together, never a wall of text.
        #expect(CardText.notes((1 ... 30).map { ("F\($0)", true, $0 == 7 ? 2 : 0) }) == ["F1, F2, F3 and 27 more aren’t shown: they couldn’t be read or are empty. 2 unsaved ratings wait there."])
        #expect(CardText.unread((1 ... 30).map { "F\($0)" }) == "F1, F2, F3 and 27 more (couldn’t be read)")
        #expect(CardText.notes([("100MSDCF", true, 0)]) == ["100MSDCF couldn’t be read, so what’s in it isn’t shown."])
    }
}
