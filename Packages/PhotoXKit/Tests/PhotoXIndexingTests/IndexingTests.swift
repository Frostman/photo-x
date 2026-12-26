import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXIndexing

struct PhotoGroupingTests {
    private func photos(_ names: [String]) -> [Photo] {
        PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 1, modificationTimeNanos: 1) })
    }

    @Test func groupsByStemIgnoringCase() {
        let p = photos(["DSC00002.ARW", "DSC00001.ARW", "dsc00001.hif", "DSC00001.XMP", "DSC00001.WAV",
                        "._DSC00001.ARW", ".DSC00001.XMP.photox-next", ".DS_Store"])
        #expect(p.map(\.stem) == ["DSC00001", "DSC00002"])
        let first = p[0]
        #expect(first.raw?.name == "DSC00001.ARW")
        #expect(first.compressed?.name == "dsc00001.hif")
        #expect(first.mainImage?.name == "dsc00001.hif")
        #expect(first.sidecar?.name == "DSC00001.XMP")
        #expect(first.sidecarName == "DSC00001.XMP", "writes keep the existing name")
        #expect(first.voiceMemo?.name == "DSC00001.WAV")
        #expect(p[1].mainImage?.name == "DSC00002.ARW", "a lone ARW is a photo")
        #expect(p[1].sidecarName == "DSC00002.xmp")
    }

    @Test func hifWinsOverJPGAndOddSidecarsAreNoted() {
        let p = photos(["A.JPG", "A.HIF", "A.ARW.xmp", "A.xmp", "B.JPG", "C.xmp", "D.MP4", "E.wav"])
        #expect(p.map(\.stem) == ["A", "B"], "a sidecar or memo alone isn't a photo")
        #expect(p[0].compressed?.name == "A.HIF")
        #expect(p[0].ignored.map(\.name) == ["A.ARW.xmp", "A.JPG"])
        #expect(p[0].sidecar?.name == "A.xmp")
    }
}

struct TimeLeftEstimatorTests {
    @Test func estimatesAfterTheFirstSecondFromTheRecentRate() {
        var e = TimeLeftEstimator(total: 100, start: 0)
        #expect(e.record(done: 5, at: 0.5) == nil, "estimating")
        #expect(e.record(done: 10, at: 1.0) == 9)           // 10/s, 90 left
        _ = e.record(done: 20, at: 2.0)
        _ = e.record(done: 22, at: 3.0)
        let late = e.record(done: 24, at: 4.0)               // last ~2 s: 4 photos in 2 s
        #expect(late.map { abs($0 - 38) < 1 } == true)
    }
}

/// Lists empty once, then for real (the iOS first-listing quirk).
final class EmptyOnceFileSystem: FileSystem {
    let base: MemoryFileSystem
    private let listed = Mutex(false)
    init(_ base: MemoryFileSystem) { self.base = base }
    func names(in folder: URL) throws(FileSystemError) -> [String] {
        if !listed.withLock({ let was = $0; $0 = true; return was }) { return [] }
        return try base.names(in: folder)
    }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
}

/// A cloud-backed folder: reading a file the first time downloads it,
/// which sets a new modification time.
final class DownloadingFileSystem: FileSystem {
    let base: MemoryFileSystem
    private let downloaded = Mutex<Set<String>>([])
    init(_ base: MemoryFileSystem) { self.base = base }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        if downloaded.withLock({ $0.insert(file.path).inserted }), let data = base.contents(file.path) {
            base.add(file.path, data: data, modificationTimeNanos: 1_800_000_000_000_000_000)
        }
        return try base.read(file, offset: offset, length: length)
    }
}

/// A cloud-backed folder that downloads a whole photo (every file of its
/// stem, each with a new modification time) the first time any of them is
/// read.
final class DownloadingPhotosFileSystem: FileSystem {
    let base: MemoryFileSystem
    private let downloaded = Mutex<Set<String>>([])
    init(_ base: MemoryFileSystem) { self.base = base }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let stem = file.deletingPathExtension().lastPathComponent
        if downloaded.withLock({ $0.insert(stem).inserted }) {
            let folder = file.deletingLastPathComponent()
            for name in try base.names(in: folder) where name.hasPrefix(stem + ".") {
                let path = folder.appending(path: name).path
                if let data = base.contents(path) { base.add(path, data: data, modificationTimeNanos: 1_800_000_000_000_000_000) }
            }
        }
        return try base.read(file, offset: offset, length: length)
    }
}

struct IndexerTests {
    static let folder = URL(fileURLWithPath: "/card/DCIM/100MSDCF")

    /// A RAW+HIF pair: the header comes from the HIF, but writes check the
    /// RAW; it's looked up after the read too.
    @Test func theRAWOfAPairIsLookedUpAfterTheHeaderRead() async throws {
        let card = MemoryFileSystem()
        card.add(Self.folder.appending(path: "DSC00001.ARW").path, data: Data(repeating: 0, count: 64))
        card.add(Self.folder.appending(path: "DSC00001.HIF").path, data: Data(repeating: 0, count: 32))
        let index = try await Indexer.index(Self.folder, using: DownloadingPhotosFileSystem(card))
        let photo = try #require(index.photos.first)
        #expect(photo.photo.raw?.fingerprint.modificationTimeNanos == 1_800_000_000_000_000_000, "the file writes check")
        #expect(photo.photo.compressed?.fingerprint.modificationTimeNanos == 1_800_000_000_000_000_000)
    }

    /// The image file indexing reads is looked up after that read, so a
    /// download the read triggers (a new modification time) is what a
    /// sidecar write later checks against.
    @Test func theImageFileIsLookedUpAfterItsHeaderRead() async throws {
        let card = MemoryFileSystem()
        card.add(Self.folder.appending(path: "DSC00001.HIF").path, data: Data(repeating: 0, count: 32))
        card.add(Self.folder.appending(path: "DSC00002.ARW").path, data: Data(repeating: 0, count: 64))
        let index = try await Indexer.index(Self.folder, using: DownloadingFileSystem(card))
        #expect(index.photos.map { ($0.photo.compressed ?? $0.photo.raw)?.fingerprint.modificationTimeNanos }
                == [1_800_000_000_000_000_000, 1_800_000_000_000_000_000])
    }

    static func syntheticCard(_ count: Int) -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        for i in 1 ... count {
            let stem = String(format: "DSC%05d", i)
            fs.add(folder.appending(path: stem + ".ARW").path, data: Data(repeating: 0, count: 64))
            fs.add(folder.appending(path: stem + ".HIF").path, data: Data(repeating: 0, count: 32))
        }
        return fs
    }

    @Test func fiveThousandPhotosWithTheFewestReads() async throws {
        let fs = Self.syntheticCard(5_000)
        fs.add(Self.folder.appending(path: "DSC00007.xmp").path, data: Data(SidecarTestXMP.rated3.utf8))
        fs.add(Self.folder.appending(path: "C0001.MP4").path, data: Data())
        let seen = Mutex<[IndexProgress]>([])
        let index = try await Indexer.index(Self.folder, using: fs, progress: { p in seen.withLock { $0.append(p) } })
        #expect(index.photos.count == 5_000)
        #expect(index.photos.first?.photo.stem == "DSC00001")
        #expect(index.photos.last?.photo.stem == "DSC05000")
        #expect(index.otherFiles == 1)
        #expect(index.photos[6].sidecar == .fields(SidecarFields(rating: "3")))
        #expect(index.rated == 1)
        #expect(index.unrated == 4_999)
        let counts = fs.counts
        #expect(counts.listings == 1)
        #expect(counts.attributeLookups == 10_001, "one per photo file")
        #expect(counts.reads["DSC00001.HIF"] == 1)
        #expect(counts.reads["DSC00001.ARW"] == nil, "the ARW isn't read when there's a HIF")
        #expect(counts.reads["DSC00007.xmp"] == 1)
        let progress = seen.withLock { $0 }
        #expect(progress.first == IndexProgress(done: 0, total: 5_000, secondsLeft: nil))
        #expect(progress.last?.done == 5_000)
        #expect(zip(progress, progress.dropFirst()).allSatisfy { $0.done < $1.done })
    }

    /// Ignored copies (a JPG beside the HIF, `<stem>.ARW.xmp`) are looked
    /// up like the photo's own files, one lookup each and never read, so
    /// the folder info counts their size. A failed lookup of one is no
    /// problem of the photo's.
    @Test func ignoredFilesAreLookedUpButNotRead() async throws {
        let fs = MemoryFileSystem()
        for (name, size) in [("DSC00001.ARW", 64), ("DSC00001.HIF", 32), ("DSC00001.JPG", 16), ("DSC00001.ARW.xmp", 8),
                             ("DSC00002.HIF", 32), ("DSC00002.JPG", 16)] {
            fs.add(Self.folder.appending(path: name).path, data: Data(repeating: 0, count: size))
        }
        fs.fail(Self.folder.appending(path: "DSC00002.JPG").path, with: FileSystemError(.attributes, name: "DSC00002.JPG", code: EIO))
        let index = try await Indexer.index(Self.folder, using: fs)
        let first = index.photos[0].photo
        #expect(first.ignored.map(\.name) == ["DSC00001.ARW.xmp", "DSC00001.JPG"])
        #expect(first.ignored.map(\.fingerprint.size) == [8, 16])
        #expect(ShootContents(index).bytes == 64 + 32 + 8 + 16 + 32)
        #expect(index.photos[1].problem == nil && !index.photos[1].unidentified)
        let counts = fs.counts
        #expect(counts.attributeLookups == 6, "one per file")
        #expect(counts.reads["DSC00001.JPG"] == nil && counts.reads["DSC00001.ARW.xmp"] == nil)
    }

    @Test func anEmptyFirstListingIsRetriedOnce() async throws {
        let index = try await Indexer.index(Self.folder, using: EmptyOnceFileSystem(Self.syntheticCard(3)))
        #expect(index.photos.count == 3)
    }

    @Test func aFolderWithoutPhotos() async throws {
        let fs = MemoryFileSystem()
        fs.add(Self.folder.appending(path: "notes.txt").path)
        await #expect(throws: IndexError.noPhotos) { try await Indexer.index(Self.folder, using: fs) }
        await #expect(throws: IndexError.self) {
            try await Indexer.index(URL(fileURLWithPath: "/nowhere"), using: fs)
        }
    }

    @Test func unreadableSidecarsAndFilesAreReportedOnThePhoto() async throws {
        let fs = Self.syntheticCard(2)
        fs.add(Self.folder.appending(path: "DSC00001.xmp").path, data: Data("not xmp".utf8))
        fs.fail(Self.folder.appending(path: "DSC00002.HIF").path, with: FileSystemError(.read, name: "DSC00002.HIF", code: EIO))
        let index = try await Indexer.index(Self.folder, using: fs)
        guard case .unreadable = index.photos[0].sidecar else { Issue.record("expected unreadable"); return }
        #expect(index.photos[0].sidecar.fields == nil, "unknown score: can't be rated over")
        #expect(index.photos[1].problem != nil)
        #expect(index.photos[1].metadata == nil)
        #expect(!index.photos[0].unidentified, "a file without EXIF isn't an error: the photo is told apart by its size")
        #expect(index.photos[1].unidentified, "its header couldn't be read")
    }

    /// The RAW's size is what tells a photo apart: a failed lookup of it
    /// leaves the photo unidentified even when the HIF's header reads.
    @Test func aRAWWhoseSizeCantBeReadLeavesThePhotoUnidentified() async throws {
        let fs = Self.syntheticCard(2)
        fs.fail(Self.folder.appending(path: "DSC00001.ARW").path, with: FileSystemError(.attributes, name: "DSC00001.ARW", code: EIO))
        let index = try await Indexer.index(Self.folder, using: fs)
        #expect(index.photos[0].unidentified)
        #expect(!index.photos[1].unidentified)
    }

    @Test func cancelling() async throws {
        let fs = Self.syntheticCard(2_000)
        let task = Task { try await Indexer.index(Self.folder, using: fs, inFlight: 1) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// The indexer on the repo's local `sample/` shoot (read-only).
struct IndexerSampleTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let sample = repo.appending(path: "sample")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: sample.path), "needs the local sample/ shoot"))
    func indexesTheSampleShoot() async throws {
        let index = try await Indexer.index(Self.sample, using: LocalFileSystem())
        #expect(index.photos.count >= 60)
        for p in index.photos {
            #expect(p.metadata != nil, "\(p.photo.stem)")
            #expect(p.thumbnail != nil, "\(p.photo.stem)")
            #expect(p.problem == nil, "\(p.photo.stem): \(p.problem ?? "")")
            if case .unreadable(let why) = p.sidecar { Issue.record("\(p.photo.stem): \(why)") }
        }
        #expect(index.photos.contains { $0.score.isRejected })
        #expect(index.rated + index.rejected + index.unrated == index.photos.count)
    }
}

enum SidecarTestXMP {
    static let rated3 = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/>
         </rdf:RDF>
        </x:xmpmeta>
        """
}

/// Reads that hang (a dropped share) until released.
final class StuckReadsFileSystem: FileSystem {
    let base: MemoryFileSystem
    private let state = Mutex((released: false, started: 0))
    init(_ base: MemoryFileSystem) { self.base = base }
    /// Reads begun so far (each hangs until `release`).
    var started: Int { state.withLock { $0.started } }
    func release() { state.withLock { $0.released = true } }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        state.withLock { $0.started += 1 }
        while !state.withLock({ $0.released }) { Thread.sleep(forTimeInterval: 0.005) }
        return try base.fingerprint(of: file)
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try base.read(file, offset: offset, length: length)
    }
}

struct NoHost: SidecarQueueHost {
    func beginAccess(to folder: URL) {}
    func endAccess(to folder: URL) {}
    func beginBackgroundWork() {}
    func endBackgroundWork() {}
}

struct StuckReadsTests {
    /// Indexing a folder whose reads all hang must not hold up a sidecar
    /// write elsewhere: more reads are stuck than Swift's pool has threads.
    @Test func aSidecarWriteGoesThroughWhileManyReadsAreStuck() async throws {
        let folder = URL(fileURLWithPath: "/nas/shoot")
        let base = MemoryFileSystem()
        for i in 1 ... 64 { base.add(folder.appending(path: String(format: "DSC%05d.JPG", i)).path, data: Data([0xFF, 0xD8])) }
        let reads = StuckReadsFileSystem(base)
        let card = URL(fileURLWithPath: "/card/DCIM/100MSDCF")
        let writes = MemoryFileSystem()
        writes.add(card.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 10))
        let sidecar = card.appending(path: "DSC00001.xmp").path

        // A Dispatch thread (it doesn't need Swift's pool) waits for the
        // sidecar while the reads are stuck, then lets the reads go, so a
        // failing run ends instead of hanging.
        let watcher = Mutex<Bool?>(nil)
        DispatchQueue.global().async {
            let end = DispatchTime.now() + .seconds(5)
            while writes.contents(sidecar) == nil, DispatchTime.now() < end { Thread.sleep(forTimeInterval: 0.01) }
            let startedWhenSeen = reads.started
            watcher.withLock { $0 = writes.contents(sidecar) != nil && startedWhenSeen >= 32 }
            reads.release()
        }

        let indexing = Task { try await Indexer.index(folder, using: reads, inFlight: 32) }
        let queue = SidecarWriteQueue(fs: writes, host: NoHost(), journal: .inMemory())
        let location = SidecarLocation(folder: card, volume: MemoryFileSystem.defaultVolume, sidecarName: "DSC00001.xmp")
        while reads.started < 32, watcher.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(5)) }
        try await queue.enqueue(.rating(of: Score(rating: Rating(5)!)), at: location, shownOnDisk: .empty,
                                photo: PhotoCheck(captureTime: nil, imageSize: 1))
        await queue.idle()
        _ = try await indexing.value
        while watcher.withLock({ $0 == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(watcher.withLock { $0 } == true, "the write waited behind stuck reads")
    }
}
