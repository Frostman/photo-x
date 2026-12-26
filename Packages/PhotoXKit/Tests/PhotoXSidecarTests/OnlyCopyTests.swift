import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

/// An interrupted write's temp file with no sidecar beside it: a whole
/// sidecar (keywords, develop settings and all) that may be the sidecar's
/// only copy (a rename-over that removed the old one first, cut off by a
/// pulled card), or a first save cut off before its rename. It's restored
/// (renamed into place, never over a sidecar), not applied; Discard is
/// still the user's to choose.
struct OnlyCopyTests {
    typealias W = SidecarWriterTests
    static let photo = JournalReplayTests.photo
    static let lightroom = Data(SidecarCorpus.lightroom.utf8)   // 3★ Red, keywords bird, heron
    static let threeRed = SidecarFields(rating: "3", label: "Red")
    static var temp: String { W.folder.appending(path: ".DSC00001.xmp.photox-next").path }
    static var sidecar: String { W.folder.appending(path: "DSC00001.xmp").path }

    /// A card with the temp file and no sidecar.
    func card() -> MemoryFileSystem {
        let fs = W.card(sidecar: nil)
        fs.add(Self.temp, data: Self.lightroom)
        return fs
    }

    @Test func aTempWithNoSidecarIsTheOnlyCopy() throws {
        let found = try #require(try SidecarWriter.leftover(at: W.location(), using: card()))
        #expect(found.sidecarMissing && found.isOnlyCopy)
        #expect(found.intended == Self.threeRed)
        // Beside a sidecar it's an ordinary leftover; unparseable, nothing to restore.
        let beside = W.card()
        beside.add(Self.temp, data: Self.lightroom)
        #expect(try SidecarWriter.leftover(at: W.location(), using: beside)?.isOnlyCopy == false)
        let torn = W.card(sidecar: nil)
        torn.add(Self.temp, data: Data(SidecarCorpus.lightroom.prefix(120).utf8))
        #expect(try SidecarWriter.leftover(at: W.location(), using: torn)?.isOnlyCopy == false)
    }

    @Test func restoringRenamesItIntoPlaceWithEverythingInIt() throws {
        let fs = card()
        #expect(try SidecarWriter.restoreLeftover(at: W.location(), shown: Self.threeRed, using: fs) == .restored(Self.threeRed))
        #expect(fs.contents(Self.sidecar) == Self.lightroom, "byte for byte: keywords and settings kept")
        #expect(fs.contents(Self.temp) == nil)
    }

    /// A sidecar appeared after it was shown: never replaced; nothing changes.
    @Test func aSidecarThatAppearedIsNeverReplaced() throws {
        let fs = card()
        let sidecar = Self.sidecar
        fs.beforeNext(.rename) { $0.add(sidecar, data: W.oldSidecar) }
        guard case .notAsShown(let now?) = try SidecarWriter.restoreLeftover(at: W.location(), shown: Self.threeRed, using: fs) else {
            Issue.record("expected it not restored"); return
        }
        #expect(!now.sidecarMissing)
        #expect(fs.contents(Self.sidecar) == W.oldSidecar)
        #expect(fs.contents(Self.temp) == Self.lightroom)
    }

    /// The queue end to end: a 5★ made with no sidecar finds the temp file;
    /// Apply is refused (it would remove the only copy), Restore renames it
    /// into place and then writes the 5★ over it, keywords kept.
    @Test func theQueueRestoresItThenWritesThePendingChange() async throws {
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: .empty, photo: Self.photo)
        await q.idle()
        guard case .leftover(let temp, _)? = await q.statuses[W.location()] else { Issue.record("expected a leftover"); return }
        #expect(temp.isOnlyCopy)
        #expect(await !q.resolve(W.location(), .applyLeftover), "Apply would remove the only copy")
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(await q.unconfirmed.isEmpty)
        #expect(fs.contents(Self.temp) == nil)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        let text = String(decoding: fs.contents(Self.sidecar) ?? Data(), as: UTF8.self)
        #expect(text.contains("heron") && text.contains("crs:Exposure2012"), "the sidecar's keywords and settings kept")
    }

    /// Discard stays the user's choice (the app asks first): the temp file
    /// goes and the pending change is written into a new sidecar.
    @Test func discardingItRemovesOnlyTheTemp() async throws {
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: .empty, photo: Self.photo)
        await q.idle()
        #expect(await q.resolve(W.location(), .discardLeftover))
        await q.idle()
        #expect(fs.contents(Self.temp) == nil)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: nil))
    }

    /// Replaced after it was shown (another device's interrupted write):
    /// shown again, nothing renamed.
    @Test func aTempReplacedSinceShownIsShownAgain() async throws {
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: .empty, photo: Self.photo)
        await q.idle()
        let other = Data(SidecarCorpus.lightroom.replacingOccurrences(of: "xmp:Rating=\"3\"", with: "xmp:Rating=\"1\"").utf8)
        fs.add(Self.temp, data: other)
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        guard case .leftover(let now, _)? = await q.statuses[W.location()] else { Issue.record("expected it shown again"); return }
        #expect(now.intended == SidecarFields(rating: "1", label: "Red"))
        #expect(fs.contents(Self.sidecar) == nil)
        #expect(fs.contents(Self.temp) == other)
    }

    /// The queue with the temp file shown as the only copy (5★ pending).
    func shown(_ fs: MemoryFileSystem, mainFile: SidecarWriteQueue.MainFile = .unchecked,
               journal: sending PendingScoresJournal = .inMemory()) async throws -> SidecarWriteQueue {
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: journal, retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: .empty, photo: Self.photo, mainFile: mainFile)
        await q.idle()
        guard case .leftover(let temp, _)? = await q.statuses[W.location()], temp.isOnlyCopy else {
            Issue.record("expected the only copy shown")
            return q
        }
        return q
    }

    /// Only beside the photo the folder showed, as any write: a photo
    /// replaced since gets nothing renamed next to it.
    @Test func restoreChecksItsStillTheSamePhoto() async throws {
        let fs = card()
        let q = try await shown(fs, mainFile: .file(JournalReplayTests.arw))
        fs.add(W.folder.appending(path: "DSC00001.ARW").path, data: Data(repeating: 2, count: 120))
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected another photo"); return }
        #expect(fs.contents(Self.sidecar) == nil)
        #expect(fs.contents(Self.temp) == Self.lightroom)
    }

    /// Shown beside a sidecar (an ordinary leftover); the sidecar is gone by
    /// the time the user's choice runs: it's shown again as the only copy,
    /// never applied or discarded unasked.
    @Test(arguments: [true, false]) func aLeftoverThatBecameTheOnlyCopyIsShownAgain(apply: Bool) async throws {
        let fs = W.card()
        fs.add(Self.temp, data: Self.lightroom)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: JournalReplayTests.green4, photo: Self.photo)
        await q.idle()
        guard case .leftover(let was, _)? = await q.statuses[W.location()], !was.isOnlyCopy else { Issue.record("expected a leftover"); return }
        fs.delete(Self.sidecar)
        #expect(await q.resolve(W.location(), apply ? .applyLeftover : .discardLeftover))
        await q.idle()
        guard case .leftover(let now, _)? = await q.statuses[W.location()] else { Issue.record("expected it shown again"); return }
        #expect(now.isOnlyCopy)
        #expect(fs.contents(Self.temp) == Self.lightroom, "not removed")
    }

    /// The rename happened but its reply was lost, or the flush after it
    /// failed: the retry finds its own restore, not another app's
    /// change, and saves the 5★ over it.
    @Test(arguments: [0, 1]) func aRestoreThatLandedUnconfirmedIsntAConflict(how: Int) async throws {
        let fs = card()
        let q = try await shown(fs)
        // The rename's reply lost (a NAS timing out), or the folder flush
        // after it failing (the read-back is in the same catch).
        if how == 0 { fs.failAfter(.rename, code: ETIMEDOUT) } else { fs.failNext(.sync, code: EIO) }
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        guard case .failed? = await q.statuses[W.location()] else { Issue.record("expected the restore unconfirmed"); return }
        fs.clearFailures()
        await q.retryWaiting()
        await q.idle()
        let after = await q.statuses
        #expect(after.isEmpty, "no conflict: \(after)")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(String(decoding: fs.contents(Self.sidecar) ?? Data(), as: UTF8.self).contains("heron"))
    }

    /// Gone by the time Restore runs: nothing to restore; the 5★ is saved
    /// into a new sidecar as any first save.
    @Test func aTempGoneBeforeRestoreLeavesTheChangeToSave() async throws {
        let fs = card()
        let q = try await shown(fs)
        fs.delete(Self.temp)
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: nil))
    }

    /// Where the volume can't rename exclusively, the sidecar's absence is
    /// checked first: restored when there's none, never over one.
    @Test(arguments: [false, true]) func restoreWithoutAnExclusiveRename(sidecarAppears: Bool) async throws {
        let fs = W.card(sidecar: nil, exclusiveRename: false)
        fs.add(Self.temp, data: Self.lightroom)
        let q = try await shown(fs)
        if sidecarAppears { fs.add(Self.sidecar, data: W.oldSidecar) }
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        if sidecarAppears {
            guard case .leftover(let now, _)? = await q.statuses[W.location()] else { Issue.record("expected it shown again"); return }
            #expect(!now.isOnlyCopy)
            #expect(fs.contents(Self.sidecar) == W.oldSidecar, "never replaced")
            #expect(fs.contents(Self.temp) == Self.lightroom)
        } else {
            #expect(await q.statuses.isEmpty)
            #expect(String(decoding: fs.contents(Self.sidecar) ?? Data(), as: UTF8.self).contains("heron"))
        }
    }

    /// After a relaunch: the journal's 5★ is taken on, its write finds the
    /// only copy, and Restore keeps everything in it.
    @Test func restoreAfterARelaunch() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-onlycopy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "pending.log")
        let fs = card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let before = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await before.enqueue(W.five, at: W.location(), shownOnDisk: .empty, photo: Self.photo)
        await before.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, .empty)])
        #expect(left == SidecarWriteQueue.ReplayLeftovers())
        await q.idle()
        guard case .leftover(let temp, _)? = await q.statuses[W.location()], temp.isOnlyCopy else { Issue.record("expected the only copy"); return }
        #expect(await q.resolve(W.location(), .restoreLeftover))
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// Restore is only for the only copy: beside a sidecar it's refused.
    @Test func restoreIsRefusedBesideASidecar() async throws {
        let fs = W.card()
        fs.add(Self.temp, data: Self.lightroom)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: JournalReplayTests.green4, photo: Self.photo)
        await q.idle()
        #expect(await !q.resolve(W.location(), .restoreLeftover))
        #expect(fs.contents(Self.temp) == Self.lightroom)
    }
}
