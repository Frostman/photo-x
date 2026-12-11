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
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "WindowModelTests-\(UUID().uuidString)")
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(UUID().uuidString).log")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journalURL)
        }
        // An earlier session journaled 4★ for DSC00002 and was killed before writing it.
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        let location = SidecarLocation(folder: dir, volume: volume, sidecarName: "DSC00002.xmp")
        try PendingScoresJournal(url: journalURL).record(.rating(of: Score(rating: Rating(4)!)), at: location,
                                                         photo: PhotoCheck(captureTime: nil, imageSize: 0), baseline: .empty)
        let model = WindowModel(journalURL: journalURL)
        await model.open(dir)
        await model.queue.idle()
        let text = try String(contentsOf: dir.appending(path: "DSC00002.xmp"), encoding: .utf8)
        #expect(text.contains("<xmp:Rating>4</xmp:Rating>"))
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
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
