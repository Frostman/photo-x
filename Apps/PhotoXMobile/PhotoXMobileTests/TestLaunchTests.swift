import Foundation
import Testing
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import PhotoXIndexing
@testable import PhotoXMobile

struct TestLaunchTests {
    @Test func parsesFixtureAndUITestFlags() {
        let o = TestLaunch.parse(["app", "-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12"])
        #expect(o == .init(uiTest: true, fixture: .synthetic(count: 12)))
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "/tmp/shoot"]).fixture == .path("/tmp/shoot"))
        #expect(TestLaunch.parse(["app", "-PhotoXSlowReads", "100"]).slowReadsMs == 100)
        #expect(TestLaunch.parse(["app", "-PhotoXSlowReads", "0"]).slowReadsMs == nil)
    }

    @Test func parsesThePinnedDay() throws {
        let day = try #require(TestLaunch.parse(["app", "-PhotoXToday", "2026-12-10"]).today)
        let parts = HolidayModel.calendar.dateComponents([.year, .month, .day], from: day)
        #expect(parts.year == 2026 && parts.month == 12 && parts.day == 10)
        #expect(TestLaunch.parse(["app", "-PhotoXToday", "December"]).today == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXToday", "2026-02-30"]).today == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXToday", "2026-13-01"]).today == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXIconDelay", "6"]).iconDelay == 6)
        #expect(TestLaunch.parse(["app", "-PhotoXIconDelay", "600"]).iconDelay == nil)
        // The unit-test host never changes the app icon.
        #expect(!TestLaunch.switchesIcon)
    }

    @Test func ignoresMalformedValues() {
        #expect(TestLaunch.parse(["app", "-PhotoXFixture"]) == .init())
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "synthetic:x"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "relative/path"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "synthetic:-1"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXUITest", "NO"]).uiTest == false)
    }

    @Test func syntheticFolderHasTwoFilesPerPhoto() throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "TestLaunchTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names == ["DSC00001.ARW", "DSC00001.HIF", "DSC00002.ARW", "DSC00002.HIF", "DSC00003.ARW", "DSC00003.HIF"])
        #expect(dir.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }
}

@MainActor
struct WindowModelTests {
    @Test func scoresAreWrittenToSidecarsAndReadBack() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "WindowModelTests-\(UUID().uuidString)")
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        let model = WindowModel(journalURL: journalURL)
        await model.open(dir)
        #expect(model.scoringBlocked("dsc00001") == nil)
        #expect(await model.score(.starTap(default: model.defaultRating), photo: "dsc00001"))
        #expect(await model.score(.rejectTap, photo: "dsc00002"))
        #expect(await model.score(.labelTap(default: .purple), photo: "dsc00002"))
        #expect(model.currentScore("dsc00001") == Score(rating: Rating(3)!))
        await model.queue.idle()

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names.filter { $0.hasSuffix(".xmp") } == ["DSC00001.xmp", "DSC00002.xmp"])
        #expect(!names.contains { $0.contains("photox-next") }, "no temp files left")
        let first = try String(contentsOf: dir.appending(path: "DSC00001.xmp"), encoding: .utf8)
        #expect(first.contains("<xmp:Rating>3</xmp:Rating>"))
        #expect(first.contains("<xmp:CreatorTool>PhotoX</xmp:CreatorTool>"))

        // Re-indexing reads the scores back; the journal is empty again.
        let index = try await Indexer.index(dir, using: LocalFileSystem())
        #expect(index.photos[0].score == Score(rating: Rating(3)!))
        #expect(index.photos[1].score == Score(label: .purple, isRejected: true))
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
    }

    @Test func unsavedScoresFromAnEarlierSessionAreWrittenWhenTheFolderOpens() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "WindowModelTests-\(UUID().uuidString)", dated: true)
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        // An earlier session journaled 4★ for DSC00002 and was killed before writing it.
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        let location = SidecarLocation(folder: dir, volume: volume, sidecarName: "DSC00002.xmp")
        let photo = try #require(try await Indexer.index(dir, using: LocalFileSystem()).photos.first { $0.photo.stem == "DSC00002" })
        #expect(WindowModel.check(photo).imageSize > 0 && WindowModel.check(photo).captureTime != nil)
        try PendingScoresJournal(url: journalURL).record(.rating(of: Score(rating: Rating(4)!)), at: location,
                                                         photo: WindowModel.check(photo), baseline: .empty)
        let model = WindowModel(journalURL: journalURL)
        await model.open(dir)
        await model.queue.idle()
        let text = try String(contentsOf: dir.appending(path: "DSC00002.xmp"), encoding: .utf8)
        #expect(text.contains("<xmp:Rating>4</xmp:Rating>"))
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
    }

    /// Reads through the local file system, except that looking up the
    /// size of `failing` fails.
    struct FailingLookups: FileSystem {
        let failing: String
        let local = LocalFileSystem()
        func names(in folder: URL) throws(FileSystemError) -> [String] { try local.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
            if file.lastPathComponent == failing { throw FileSystemError(.attributes, name: failing, code: EIO) }
            return try local.fingerprint(of: file)
        }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try local.read(file, offset: offset, length: length)
        }
    }

    /// An earlier session journaled 4★ for DSC00002 (made on `made`); the
    /// folder is opened with DSC00002.ARW's size lookup failing if `lookupFails`.
    private func reopen(made: PhotoCheck, lookupFails: Bool) async throws -> (model: WindowModel, dir: URL, journal: URL, record: PendingScore) {
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "WindowModelTests-\(UUID().uuidString)")
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        let location = SidecarLocation(folder: dir, volume: volume, sidecarName: "DSC00002.xmp")
        let journal = try PendingScoresJournal(url: journalURL)
        try journal.record(.rating(of: Score(rating: Rating(4)!)), at: location, photo: made, baseline: .empty)
        let record = try #require(journal.records[location])
        let model = WindowModel(fileSystem: lookupFails ? FailingLookups(failing: "DSC00002.ARW") : LocalFileSystem(),
                                journalURL: journalURL)
        await model.open(dir)
        await model.queue.idle()
        return (model, dir, journalURL, record)
    }

    /// The photo under the name can't be identified now (its RAW's size
    /// couldn't be read): the earlier change is kept for later, counted as
    /// a problem, not written, and a tap on the photo can't drop it.
    @Test func anEarlierChangeForAPhotoThatCantBeIdentifiedIsKept() async throws {
        let (model, dir, journalURL, record) = try await reopen(made: PhotoCheck(captureTime: nil, imageSize: 0), lookupFails: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        guard case .shoot(let shoot) = model.screen else { Issue.record("expected a shoot"); return }
        #expect(shoot.strayChanges.isEmpty, "not called another photo's")
        #expect(shoot.unidentifiedChanges == [record])
        #expect(shoot.problems == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "DSC00002.xmp").path), "nothing written")

        #expect(await !model.score(.setRating(Rating(2)!), photo: "dsc00002"), "refused")
        #expect(model.lastError == WindowModel.earlierChangeBlocks)
        await model.queue.idle()
        #expect(try PendingScoresJournal(url: journalURL).records.values.map(\.self) == [record], "the earlier change is kept")
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "DSC00002.xmp").path))
    }

    private func openShoot(_ model: WindowModel) -> WindowModel.Shoot? {
        if case .shoot(let shoot) = model.screen { return shoot }
        return nil
    }

    /// Waits until `condition` holds; records an issue if it never does.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "timed out")
    }

    /// Another photo has the name now: a tap on it doesn't silently drop the
    /// earlier photo's change; the user discards it first, then can score.
    @Test func aTapDoesntDropAnotherPhotosEarlierChange() async throws {
        let (model, dir, journalURL, record) = try await reopen(made: PhotoCheck(captureTime: nil, imageSize: 999), lookupFails: false)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        #expect(try #require(openShoot(model)).strayChanges == [record])
        #expect(await !model.score(.setRating(Rating(2)!), photo: "dsc00002"), "refused")
        #expect(model.lastError == WindowModel.earlierChangeBlocks)
        await model.queue.idle()
        #expect(try PendingScoresJournal(url: journalURL).records.values.map(\.self) == [record], "the earlier change is kept")
        #expect(try #require(openShoot(model)).strayChanges == [record], "still listed")

        // Discarded by the user: the photo can be scored.
        model.discardEarlierChange(record)
        try await waitUntil { openShoot(model)?.strayChanges.isEmpty == true }
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
        #expect(await model.score(.setRating(Rating(2)!), photo: "dsc00002"))
        await model.queue.idle()
        let text = try String(contentsOf: dir.appending(path: "DSC00002.xmp"), encoding: .utf8)
        #expect(text.contains("<xmp:Rating>2</xmp:Rating>"))
    }

    /// Made while the photo couldn't be identified (no size, no capture
    /// time), opened now that it can be: still can't be matched, so it's
    /// kept and listed with its values; discarded, the photo can be scored.
    @Test func aChangeMadeWhileUnidentifiedIsKeptWhenThePhotoIsReadable() async throws {
        let made = PhotoCheck(captureTime: nil, imageSize: PhotoCheck.unknownSize)
        let (model, dir, journalURL, record) = try await reopen(made: made, lookupFails: false)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        let shoot = try #require(openShoot(model))
        #expect(shoot.unidentifiedChanges == [record] && shoot.strayChanges.isEmpty)
        #expect(shoot.problems == 1)
        #expect(record.intent.applied(to: record.baseline).score == Score(rating: Rating(4)!), "what the list shows")
        #expect(await !model.score(.setRating(Rating(2)!), photo: "dsc00002"), "refused")
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "DSC00002.xmp").path), "nothing written")

        model.discardEarlierChange(record)
        try await waitUntil { openShoot(model)?.unidentifiedChanges.isEmpty == true }
        #expect(await model.score(.setRating(Rating(2)!), photo: "dsc00002"))
        await model.queue.idle()
        let text = try String(contentsOf: dir.appending(path: "DSC00002.xmp"), encoding: .utf8)
        #expect(text.contains("<xmp:Rating>2</xmp:Rating>"))
    }

    /// Made on a photo without a capture time (only its size known): not the
    /// same photo for certain after a relaunch, so it's asked about, never
    /// written by itself. The user's Apply writes it (over the sidecar as it
    /// was), and the photo can be scored again.
    @Test func anEarlierChangeThatIsntCertainIsWrittenOnlyOnApply() async throws {
        let size = Int64("PhotoX test ARW".utf8.count)
        let (model, dir, journalURL, record) = try await reopen(made: PhotoCheck(captureTime: nil, imageSize: size), lookupFails: false)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        #expect(try #require(openShoot(model)).unidentifiedChanges == [record])
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "DSC00002.xmp").path), "nothing written by itself")
        model.applyEarlierChange(record)
        try await waitUntil { openShoot(model)?.unidentifiedChanges.isEmpty == true }
        await model.queue.idle()
        let text = try String(contentsOf: dir.appending(path: "DSC00002.xmp"), encoding: .utf8)
        #expect(text.contains("<xmp:Rating>4</xmp:Rating>"))
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
        #expect(await model.score(.setRating(Rating(2)!), photo: "dsc00002"))
    }

    /// Discarding one earlier change leaves the others, listed and kept.
    @Test func discardingOneEarlierChangeKeepsTheOthers() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "WindowModelTests-\(UUID().uuidString)")
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        let journal = try PendingScoresJournal(url: journalURL)
        for name in ["DSC00001.xmp", "DSC00002.xmp"] {
            try journal.record(.rating(of: Score(rating: Rating(4)!)), at: SidecarLocation(folder: dir, volume: volume, sidecarName: name),
                               photo: PhotoCheck(captureTime: nil, imageSize: 999), baseline: .empty)
        }
        let model = WindowModel(journalURL: journalURL)
        await model.open(dir)
        let strays = try #require(openShoot(model)).strayChanges
        #expect(strays.map(\.location.sidecarName) == ["DSC00001.xmp", "DSC00002.xmp"])
        model.discardEarlierChange(strays[0])
        try await waitUntil { openShoot(model)?.strayChanges.count == 1 }
        #expect(openShoot(model)?.strayChanges == [strays[1]])
        #expect(try PendingScoresJournal(url: journalURL).records.values.map(\.self) == [strays[1]])
    }

    /// Labs' card test changes only a photo it can tell apart: a pin on a
    /// photo whose size couldn't be read is refused.
    @Test func aCardTestPinOnAnUnidentifiedPhotoIsRefused() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "WindowModelTests-\(UUID().uuidString)", sidecars: 2)
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        let model = WindowModel(fileSystem: FailingLookups(failing: "DSC00002.ARW"), journalURL: journalURL)
        await model.open(dir)
        let photo = try #require(openShoot(model)?.photo("dsc00002"))
        #expect(photo.unidentified)
        let pin = WindowModel.CardTestPin(folder: dir, photo: WindowModel.check(photo))
        #expect(await !model.score(.setRating(Rating(5)!), photo: "dsc00002", pin: pin))
        await model.queue.idle()
        let fields = try SidecarEditor.read(Data(contentsOf: dir.appending(path: "DSC00002.xmp")))
        #expect(fields.rating == "2", "nothing written")
    }

    @Test func indexesAFolderIntoAShoot() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "WindowModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("._DSC00001.HIF").path, contents: Data())
        let model = WindowModel()
        await model.open(dir)
        guard case .shoot(let shoot) = model.screen else { Issue.record("expected a shoot, got \(model.screen)"); return }
        #expect(shoot.index.photos.map(\.photo.stem) == ["DSC00001", "DSC00002"])
        let snapshot = TestSnapshot(model)
        #expect(snapshot.screen == "shoot")
        #expect(snapshot.photoCount == 2)
        #expect(snapshot.unrated == 2)
        model.close()
        #expect(model.screen == .start(message: nil))
    }

    /// Lists instantly, except the folder named `held`, which waits until
    /// `release()`; lets the tests order a slow listing against newer requests.
    final class HeldFileSystem: FileSystem {
        let held: String
        private let gate = DispatchSemaphore(value: 0)
        init(held: String) { self.held = held }
        func release() { gate.signal() }
        func names(in folder: URL) throws(FileSystemError) -> [String] {
            if folder.lastPathComponent == held { gate.wait() }
            return ["\(folder.lastPathComponent).HIF"]
        }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
            FileFingerprint(name: file.lastPathComponent, size: 1, modificationTimeNanos: 1)
        }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { Data() }
    }

    private func waitUntilIndexing(_ model: WindowModel) async {
        for _ in 0 ..< 500 {
            if case .indexing = model.screen { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("never started indexing")
    }

    @Test func cancelDuringIndexingWins() async {
        let fs = HeldFileSystem(held: "A")
        let model = WindowModel(fileSystem: fs)
        let opening = Task { await model.open(URL(filePath: "/x/A")) }
        await waitUntilIndexing(model)
        model.cancel()
        fs.release()
        await opening.value
        #expect(model.screen == .start(message: nil))
    }

    @Test func laterOpenWinsOverAnEarlierSlowerOne() async {
        let fs = HeldFileSystem(held: "A")
        let model = WindowModel(fileSystem: fs)
        let first = Task { await model.open(URL(filePath: "/x/A")) }
        await waitUntilIndexing(model)
        await model.open(URL(filePath: "/x/B"))
        guard case .shoot(let shoot) = model.screen else { Issue.record("expected B's shoot"); return }
        #expect(shoot.folderName == "B")
        fs.release()
        await first.value
        guard case .shoot(let still) = model.screen else { Issue.record("expected B's shoot"); return }
        #expect(still.folderName == "B")
    }

    @Test func reportsAMissingOrEmptyFolder() async throws {
        let model = WindowModel()
        await model.open(URL(filePath: "/nonexistent-\(UUID().uuidString)"))
        guard case .start(let message?) = model.screen else { Issue.record("expected a message"); return }
        #expect(message.hasPrefix("Couldn’t open"))
        let empty = try TestLaunch.makeSyntheticFolder(count: 0, folderName: "WindowModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: empty) }
        FileManager.default.createFile(atPath: empty.appendingPathComponent("notes.txt").path, contents: Data())
        await model.open(empty)
        #expect(model.screen == .start(message: "No photos found in \(empty.lastPathComponent)."))
    }
}
