import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXLabs
import PhotoXModel
import PhotoXSidecar
import StoreKit
import Testing
@testable import PhotoXMobile

@MainActor
struct CardTestModelTests {
    struct Fixture {
        let dir: URL
        let journal: URL
        let cardTest: URL

        func remove() {
            for url in [dir, journal, cardTest.deletingLastPathComponent()] { try? FileManager.default.removeItem(at: url) }
        }

        /// `gated`: as in an App Store build, where Start is hidden.
        /// `quiet`: how long a card that stopped answering shows only as
        /// saving.
        @MainActor func model(writeFS: any SidecarFileSystem = LocalFileSystem(), gated: Bool = false,
                              quiet: Duration = Reconnector.quiet) async -> WindowModel {
            let model = WindowModel(writeFS: writeFS, journalURL: journal, labsURL: nil, cardTestURL: cardTest, reconnectQuiet: quiet)
            if !gated { await model.cardTest.checkAllowed() }
            return model
        }
    }

    /// 8 photos; DSC00001–3 have sidecars (2★, except DSC00003: no rating).
    func fixture(sidecars: Int = 3) throws -> Fixture {
        let id = UUID().uuidString
        let dir = try TestLaunch.makeSyntheticFolder(count: 8, folderName: "CardTestTests-\(id)", sidecars: sidecars)
        if sidecars >= 3 {
            try Data(#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Label="Red"/></rdf:RDF></x:xmpmeta>"#.utf8)
                .write(to: dir.appending(path: "DSC00003.xmp"))
        }
        let tmp = FileManager.default.temporaryDirectory
        return Fixture(dir: dir, journal: tmp.appending(path: "journal-\(id).log"),
                       cardTest: tmp.appending(path: "cardtest-\(id)/card-test.json"))
    }

    func waitUntil(seconds: Int = 10, _ condition: () -> Bool) async {
        for _ in 0 ..< seconds * 40 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    func ratings(_ dir: URL) async throws -> [String: String?] {
        let index = try await Indexer.index(dir, using: LocalFileSystem())
        var out: [String: String?] = [:]
        for photo in index.photos where photo.photo.sidecar != nil { out[photo.photo.sidecarName] = photo.sidecar.fields?.rating }
        return out
    }

    func xmpNames(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".xmp") }.sorted()
    }

    @Test func gateAllowsTestFlightAndXcodeBuildsOnly() {
        #expect(LabsGate.allows(environment: .sandbox))
        #expect(LabsGate.allows(environment: .xcode))
        #expect(!LabsGate.allows(environment: .production))
        #expect(!LabsGate.allows(environment: nil))
    }

    @Test func changesOnlyExistingSidecarsAndRestoresEveryRating() async throws {
        let f = try fixture()
        defer { f.remove() }
        let before = try await ratings(f.dir)
        #expect(before == ["DSC00001.xmp": "2", "DSC00002.xmp": "2", "DSC00003.xmp": String?.none])
        let model = await f.model()
        await model.open(f.dir)
        #expect(model.cardTest.blocked(model) == nil)
        await model.cardTest.start(model)
        #expect(model.cardTest.state == .running)
        // The ratings to restore are on the device before anything changes.
        #expect(CardTestStore(url: f.cardTest).load()?.entries.count == 3)
        await waitUntil { model.cardTest.sent >= 7 }
        model.cardTest.stop()
        await model.queue.idle()
        #expect(model.cardTest.state == .stopped("Stopped."))
        #expect(try await ratings(f.dir) != before, "the test changed ratings")
        #expect(try xmpNames(f.dir) == ["DSC00001.xmp", "DSC00002.xmp", "DSC00003.xmp"], "no new sidecars, no temp files")

        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
        #expect(try await ratings(f.dir) == before)
        #expect(try xmpNames(f.dir) == ["DSC00001.xmp", "DSC00002.xmp", "DSC00003.xmp"])
        let label = try String(contentsOf: f.dir.appending(path: "DSC00003.xmp"), encoding: .utf8)
        #expect(label.contains("Red"), "fields the test doesn't touch stay")
        #expect(model.cardTest.unrestored == nil)
        #expect(CardTestStore(url: f.cardTest).load() == nil)
        #expect(try PendingScoresJournal(url: f.journal).records.isEmpty)
    }

    @Test func aTestCutShortIsRestoredAfterARelaunch() async throws {
        let f = try fixture()
        defer { f.remove() }
        let before = try await ratings(f.dir)
        let first = await f.model()
        await first.open(f.dir)
        await first.cardTest.start(first)
        await waitUntil { first.cardTest.sent >= 4 }
        first.cardTest.stop()
        await first.queue.idle()

        // Relaunch, in a build without the Dangerous section (an App Store
        // update): the saved test is waiting and can still be restored.
        let second = await f.model(gated: true)
        #expect(!second.cardTest.allowed)
        #expect(second.cardTest.unrestored?.folderName == f.dir.lastPathComponent)
        #expect(second.cardTest.blocked(second) == "The card test is only in TestFlight builds.")
        await second.open(f.dir)
        guard case .shoot(let shoot) = second.screen else { Issue.record("expected a shoot"); return }
        #expect(second.cardTest.isTested(shoot))
        await second.cardTest.restore(second)
        #expect(second.cardTest.state == .restored(3))
        #expect(try await ratings(f.dir) == before)
    }

    @Test func aSecondRunWaitsForRestore() async throws {
        let f = try fixture()
        defer { f.remove() }
        let model = await f.model()
        await model.open(f.dir)
        await model.cardTest.start(model)
        await waitUntil { model.cardTest.sent >= 4 }
        model.cardTest.stop()
        #expect(model.cardTest.blocked(model) == "Restore the last card test first.")
        let saved = CardTestStore(url: f.cardTest).load()
        await model.cardTest.start(model)
        #expect(model.cardTest.state == .stopped("Stopped."))
        #expect(CardTestStore(url: f.cardTest).load() == saved, "the originals stay as first saved")
        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
        #expect(model.cardTest.blocked(model) == nil)
    }

    @Test func refusesWithoutSidecarsAndWhileAnotherFoldersTestIsUnrestored() async throws {
        let bare = try fixture(sidecars: 0)
        defer { bare.remove() }
        let model = await bare.model()
        await model.open(bare.dir)
        #expect(model.cardTest.blocked(model)?.hasPrefix("No photo here has a sidecar") == true)
        await model.cardTest.start(model)
        #expect(model.cardTest.state == .idle)
        #expect(try xmpNames(bare.dir).isEmpty)

        let f = try fixture()
        defer { f.remove() }
        try CardTestStore(url: f.cardTest).save(CardTestRecord(
            started: Date(), folder: URL(fileURLWithPath: "/card/DCIM/100MSDCF"), volume: VolumeIdentity(kind: .volumeUUID, value: "other"),
            entries: ["DSC00001.xmp": .init(original: "1", photo: PhotoCheck(captureTime: nil, imageSize: 0))]))
        let other = await f.model()
        await other.open(f.dir)
        #expect(other.cardTest.blocked(other)?.hasPrefix("Restore the last card test first") == true)
        let unchanged = try await ratings(f.dir)
        await other.cardTest.start(other)
        #expect(other.cardTest.state == .idle)
        #expect(try await ratings(f.dir) == unchanged)
        await other.cardTest.restore(other)
        #expect(other.cardTest.unrestored?.folderName == "100MSDCF", "another folder's test isn't restored here")
        await other.cardTest.forget()
        #expect(other.cardTest.unrestored == nil)
        #expect(other.cardTest.blocked(other) == nil)
    }

    @Test func aDamagedSavedTestBlocksUntilForgotten() async throws {
        let f = try fixture()
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.cardTest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: f.cardTest)
        let model = await f.model()
        await model.open(f.dir)
        #expect(model.cardTest.unreadable)
        #expect(model.cardTest.blocked(model)?.contains("can’t be read") == true)
        // Still damaged: reading again changes nothing.
        model.cardTest.readSavedAgain()
        #expect(model.cardTest.unreadable)
        await model.cardTest.forget()
        #expect(model.cardTest.blocked(model) == nil)
    }

    /// Storage was only busy: once the saved test reads, it's back.
    @Test func aSavedTestThatReadsAgainIsBack() async throws {
        let f = try fixture()
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.cardTest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: f.cardTest)
        let model = await f.model()
        #expect(model.cardTest.unreadable)
        // A good record now (as a test that ran on another photo would have saved).
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: f.dir))
        let record = CardTestRecord(started: Date(), folder: f.dir, volume: volume, entries: [:])
        try CardTestStore(url: f.cardTest).save(record)
        model.cardTest.readSavedAgain()
        #expect(!model.cardTest.unreadable)
        #expect(model.cardTest.unrestored?.folderName == f.dir.lastPathComponent)
    }

    /// The card's folder disappears while `pulled` (a pulled card or a
    /// dropped share): every write fails as a wrong volume would, and a look
    /// finds no folder. `swapped`: another card in the slot.
    final class PullableFileSystem: SidecarFileSystem, @unchecked Sendable {
        let base = LocalFileSystem()
        private let lock = NSLock()
        private var isPulled = false
        private var isSwapped = false
        var pulled: Bool {
            get { lock.withLock { isPulled } }
            set { lock.withLock { isPulled = newValue } }
        }
        var swapped: Bool {
            get { lock.withLock { isSwapped } }
            set { lock.withLock { isSwapped = newValue } }
        }

        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try base.read(file, offset: offset, length: length)
        }
        func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? {
            if swapped { return VolumeIdentity(kind: .volumeUUID, value: "ANOTHER-CARD") }
            if pulled { throw FileSystemError(.volume, name: folder.lastPathComponent, code: ENOENT) }
            return try base.volumeIdentity(of: folder)
        }
        func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
            if pulled || swapped { throw FileSystemError.wrongVolume(folder) }
            return try base.withFolder(folder, on: volume, body)
        }
    }

    /// A pulled card (owner, 2026-12-26): its score waits, amber, while
    /// PhotoX looks for the card by itself; it stays listed after the shoot
    /// is closed, and once the card is back it's saved with nothing tapped.
    @Test func anUnsavedScoreStaysVisibleAfterClosingTheShoot() async throws {
        let f = try fixture()
        defer { f.remove() }
        let fs = PullableFileSystem()
        // Past its quiet 30 s at once: this is about what shows after.
        let model = await f.model(writeFS: fs, gated: true, quiet: .zero)
        await model.open(f.dir)
        fs.pulled = true
        guard case .shoot(let shoot) = model.screen else { Issue.record("no shoot"); return }
        let id = shoot.index.photos[0].id
        #expect(await model.score(.setRating(Rating(5)!), photo: id))
        await waitUntil(seconds: 30) { if case .failed? = model.status(id) { true } else { false } }
        #expect(model.unsavedElsewhere.isEmpty, "the open shoot shows its own banner")
        #expect(model.unsavedBanner == WindowModel.Banner(state: .waiting, count: 1,
                                                          text: "1 photo’s score waits to be saved: a card, drive or share isn’t answering"),
                "amber: PhotoX looks for the card by itself")
        #expect(model.saveSummary == SaveSummary(state: .waiting, count: 1))
        #expect(model.saveState(id) == .waiting)

        model.close()
        let entries = model.unsavedElsewhere.map { (e: WindowModel.UnsavedFolder) -> WindowModel.UnsavedFolder in
            var e = e
            e.key = ""
            return e
        }
        #expect(entries == [WindowModel.UnsavedFolder(name: f.dir.lastPathComponent, count: 1, stuck: true, failed: false, needsChoice: false)])
        #expect(model.stuckElsewhere == 1)

        // The card is back: written by itself at the next look (the photo
        // checked first), and the banner goes.
        fs.pulled = false
        await waitUntil(seconds: 30) { model.unsavedElsewhere.isEmpty }
        #expect(try await ratings(f.dir)["DSC00001.xmp"] == "5")
        #expect(model.app.reconnector.outages.isEmpty)
    }

    /// Pulled (owner, 2026-12-26): for its first 30 s (here 2 s) the score
    /// shows only as saving (the glyph, no banner), and Close asks; then
    /// amber, with nothing else happening to make it change.
    @Test func aPulledCardShowsSavingForItsQuietSecondsThenWaits() async throws {
        let f = try fixture()
        defer { f.remove() }
        let fs = PullableFileSystem()
        let model = await f.model(writeFS: fs, gated: true, quiet: .seconds(2))
        await model.open(f.dir)
        fs.pulled = true
        guard case .shoot(let shoot) = model.screen else { Issue.record("no shoot"); return }
        let id = shoot.index.photos[0].id
        #expect(await model.score(.setRating(Rating(5)!), photo: id))
        await waitUntil(seconds: 30) { if case .failed? = model.status(id) { true } else { false } }
        try await Task.sleep(for: .milliseconds(1100))
        model.refreshSaving()
        #expect(model.unsavedBanner == nil, "quiet: no banner yet")
        #expect(model.saveState(id) == .saving, "the glyph says saving")
        #expect(!model.photoNeedsAttention(id), "no ! yet")
        #expect(model.saveCounts.saving == 1 && model.saveCounts.waiting == 0)
        await model.requestClose()
        #expect(model.closePrompt == .asking(needsYou: 0), "Close asks: it's still on its way")
        model.cancelClose()
        await waitUntil(seconds: 10) { model.unsavedBanner?.state == .waiting }
        #expect(model.unsavedBanner?.state == .waiting, "amber after its quiet seconds")
        #expect(model.saveState(id) == .waiting)
    }

    /// Another card in the slot: red at the first look, nothing written to
    /// it; the score waits for the user.
    @Test func anotherCardInTheSlotNeedsTheUser() async throws {
        let f = try fixture()
        defer { f.remove() }
        let before = try await ratings(f.dir)
        let fs = PullableFileSystem()
        let model = await f.model(writeFS: fs, gated: true)
        await model.open(f.dir)
        fs.swapped = true
        guard case .shoot(let shoot) = model.screen else { Issue.record("no shoot"); return }
        let id = shoot.index.photos[0].id
        #expect(await model.score(.setRating(Rating(5)!), photo: id))
        await waitUntil(seconds: 30) { model.saveState(id) == .needsYou }
        #expect(model.unsavedBanner?.state == .needsYou)
        #expect(try await ratings(f.dir) == before, "nothing written")
        // Nothing left to save by itself: Close doesn't ask (the banner
        // and the start screen show it).
        try await Task.sleep(for: .milliseconds(1100))
        await model.requestClose()
        #expect(model.closePrompt == nil)
        if case .shoot = model.screen { Issue.record("expected the shoot closed") }
    }

    /// A change left on the device for a folder that's then opened
    /// read-only (a test fixture) is never written there.
    @Test func aReadOnlyFolderIsntWrittenByAReplay() async throws {
        let f = try fixture()
        defer { f.remove() }
        let before = try await ratings(f.dir)
        let fs = PullableFileSystem()
        let first = await f.model(writeFS: fs, gated: true)
        await first.open(f.dir)
        fs.pulled = true
        guard case .shoot(let shoot) = first.screen else { Issue.record("no shoot"); return }
        #expect(await first.score(.setRating(Rating(5)!), photo: shoot.index.photos[0].id))
        await first.queue.idle()
        #expect(try PendingScoresJournal(url: f.journal).records.count == 1, "left on the device")

        // Relaunch; the folder is read-only now.
        let second = await f.model(gated: true)
        second.readOnlyFolders.insert(f.dir.standardizedFileURL.path)
        await second.open(f.dir)
        await second.queue.idle()
        #expect(try await ratings(f.dir) == before, "nothing written")
        #expect(try PendingScoresJournal(url: f.journal).records.count == 1, "still kept for later")
    }

    @Test func aPulledCardStopsTheTestAndRestoreFinishesOnceItIsBack() async throws {
        let f = try fixture()
        defer { f.remove() }
        let before = try await ratings(f.dir)
        let fs = PullableFileSystem()
        let model = await f.model(writeFS: fs)
        await model.open(f.dir)
        await model.cardTest.start(model)
        await waitUntil { model.cardTest.sent >= 3 }
        fs.pulled = true
        await waitUntil(seconds: 30) { model.cardTest.state != .running }
        guard case .stopped(let why) = model.cardTest.state else {
            Issue.record("expected the test to stop, got \(model.cardTest.state)")
            return
        }
        #expect(why.contains("didn’t go through"), "\(why)")
        await model.queue.idle()
        #expect(!(await model.queue.unconfirmed).isEmpty, "the failed change waits")

        // Restore while the card is still out: nothing is lost, it says so.
        await model.cardTest.restore(model)
        guard case .failed = model.cardTest.state else { Issue.record("expected waiting, got \(model.cardTest.state)"); return }
        #expect(model.cardTest.unrestored != nil)

        // The card is back: Restore retries and finishes.
        fs.pulled = false
        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
        #expect(try await ratings(f.dir) == before)
        #expect(try xmpNames(f.dir) == ["DSC00001.xmp", "DSC00002.xmp", "DSC00003.xmp"])
        #expect(try PendingScoresJournal(url: f.journal).records.isEmpty)
    }

    @Test func theTestsPhotosCantBeRatedUntilRestored() async throws {
        let f = try fixture()
        defer { f.remove() }
        let model = await f.model()
        await model.open(f.dir)
        await model.cardTest.start(model)
        await waitUntil { model.cardTest.sent >= 3 }
        model.cardTest.stop()
        await model.queue.idle()
        #expect(model.scoringBlocked("dsc00001")?.contains("Labs card test") == true)
        #expect(!(await model.score(.setRating(Rating(5)!), photo: "dsc00001")))
        model.lastError = nil
        // Other photos rate as usual.
        #expect(model.scoringBlocked("dsc00004") == nil)
        #expect(await model.score(.setRating(Rating(4)!), photo: "dsc00004"))
        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
        #expect(model.scoringBlocked("dsc00001") == nil)
        let after = try await ratings(f.dir)
        #expect(after["DSC00001.xmp"] == .some("2"))
        #expect(after["DSC00004.xmp"] == .some("4"), "the user's own rating on another photo stays")
    }

    @Test func forgettingUnlocksThePhotos() async throws {
        let f = try fixture()
        defer { f.remove() }
        let model = await f.model()
        await model.open(f.dir)
        await model.cardTest.start(model)
        await waitUntil { model.cardTest.sent >= 2 }
        await model.cardTest.forget()
        #expect(model.cardTest.unrestored == nil)
        #expect(CardTestStore(url: f.cardTest).load() == nil)
        #expect(model.scoringBlocked("dsc00001") == nil)
        let sent = model.cardTest.sent
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.cardTest.sent == sent, "the run ended")
    }

    @Test func startingTwiceRunsOneLoop() async throws {
        let f = try fixture()
        defer { f.remove() }
        let model = await f.model()
        await model.open(f.dir)
        async let a: Void = model.cardTest.start(model)
        async let b: Void = model.cardTest.start(model)
        _ = await (a, b)
        await waitUntil { model.cardTest.sent >= 3 }
        model.cardTest.stop()
        try await Task.sleep(for: .milliseconds(800))
        let sent = model.cardTest.sent
        try await Task.sleep(for: .milliseconds(800))
        #expect(model.cardTest.sent == sent, "no second loop keeps going")
        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
    }

    @Test func switchingShootsStopsTheTestAndWritesNothingThere() async throws {
        let f = try fixture()
        let other = try fixture(sidecars: 0)
        defer { f.remove(); other.remove() }
        let model = await f.model()
        await model.open(f.dir)
        await model.cardTest.start(model)
        await waitUntil { model.cardTest.sent >= 2 }
        // Same file names, another folder.
        await model.open(other.dir)
        await waitUntil { model.cardTest.state != .running }
        #expect(model.cardTest.state != .running)
        await model.queue.idle()
        #expect(try xmpNames(other.dir).isEmpty, "nothing written in the other shoot")
        await model.open(f.dir)
        await model.cardTest.restore(model)
        #expect(model.cardTest.state == .restored(3))
    }

    @Test func aSameNamedFolderWithOtherPhotosIsNotRestored() async throws {
        let f = try fixture()
        defer { f.remove() }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: f.dir))
        // A saved test on this folder name and volume, but other photos
        // (different capture time or size): never written.
        try CardTestStore(url: f.cardTest).save(CardTestRecord(
            started: Date(), folder: f.dir, volume: volume,
            entries: ["DSC00001.xmp": .init(original: "5", photo: PhotoCheck(captureTime: nil, imageSize: 123_456))]))
        let model = await f.model()
        await model.open(f.dir)
        let before = try await ratings(f.dir)
        await model.cardTest.restore(model)
        guard case .failed(let why) = model.cardTest.state else { Issue.record("expected a refusal"); return }
        #expect(why.contains("aren’t the same photos"))
        await model.queue.idle()
        #expect(try await ratings(f.dir) == before)
        #expect(model.cardTest.unrestored != nil)
    }
}
