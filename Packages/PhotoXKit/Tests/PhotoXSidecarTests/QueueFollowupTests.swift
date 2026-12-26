import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

/// More regressions from review (each failed on an earlier version).
struct QueueFollowupTests {
    typealias W = SidecarWriterTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let photo = PhotoCheck(captureTime: nil, imageSize: 100)
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "pending.log")
    }

    /// flush fails after rename (5 landed), value changes to 3, the next attempt fails BEFORE the rename.
    @Test func twoFailuresThenOurOwnWriteIsNotAConflict() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.zero, .zero, .zero])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        try await q.enqueue(.rating(of: Score(rating: Rating(3)!)), at: W.location(), shownOnDisk: Self.green4)
        fs.failNext(.read, name: "DSC00001.xmp", code: EIO)   // attempt 2 fails reading
        gate.release()
        await q.idle()
        let s = await q.statuses[W.location()]
        #expect(s == nil, "status: \(String(describing: s))")
        #expect(try W.fields(fs) == SidecarFields(rating: "3", label: "Green"))
    }

    /// Apply journals+merges, remove fails; later the user picks Discard.
    @Test func discardAfterAFailedApplyWritesOnlyTheNewerChange() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: ".DSC00001.xmp.photox-next").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        fs.failNext(.remove, code: EIO)
        #expect(await q.resolve(W.location(), .applyLeftover))
        await q.idle()
        await q.retryWaiting()
        await q.idle()
        #expect(await q.resolve(W.location(), .discardLeftover))
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "4", label: "Red"))
    }

    /// the inline own-write retry fails before its rename.
    @Test func theOwnWriteRetryFailingBeforeItsRenameStillSettles() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.zero, .zero, .zero])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        try await q.enqueue(.rating(of: Score(rating: Rating(3)!)), at: W.location(), shownOnDisk: Self.green4)
        fs.failNext(.create, code: EIO)
        gate.release()
        await q.idle()
        #expect(await q.statuses[W.location()] == nil)
    }

    /// a compaction that can't run refuses every change.
    @Test func aFailedCompactionDoesntRefuseTheChange() throws {
        let url = try scratch()
        let j = try PendingScoresJournal(url: url, compactAfter: 2)
        try j.record(.label(.blue), at: W.location(), photo: Self.photo, baseline: .empty)
        try j.record(.label(.red), at: W.location(), photo: Self.photo, baseline: .empty)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent().appending(path: ".pending.log.compact"), withIntermediateDirectories: true)
        #expect(throws: Never.self) {
            try j.record(.label(.purple), at: W.location(), photo: Self.photo, baseline: .empty)
        }
    }

    /// With live records at the threshold, appends don't each rewrite the file.
    @Test func appendsDontEachCompactOnceRecordsReachTheThreshold() throws {
        let url = try scratch()
        let j = try PendingScoresJournal(url: url, compactAfter: 3)
        var inodes = Set<UInt64>()
        for i in 1 ... 8 {
            try j.record(.label(.blue), at: W.location("DSC0000\(i).xmp"), photo: Self.photo, baseline: .empty)
            var s = stat()
            stat(url.path, &s)
            inodes.insert(s.st_ino)
        }
        #expect(inodes.count <= 3, "compacted \(inodes.count - 1) times in 8 appends")
        #expect(try PendingScoresJournal(url: url).records.count == 8)
    }
}
