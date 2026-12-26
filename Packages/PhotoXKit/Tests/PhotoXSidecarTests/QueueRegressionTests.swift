import CryptoKit
import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

/// Regressions found in review (each failed on an earlier version).
struct QueueRegressionTests {
    typealias W = SidecarWriterTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let photo = PhotoCheck(captureTime: nil, imageSize: 100)

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-regress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "pending.log")
    }

    /// Apply-leftover journals the leftover as the LATER intent, the queue as the EARLIER one.
    @Test func applyingALeftoverLeavesNoJournalRecordThatCouldRevertANewerChange() async throws {
        let url = try scratch()
        let fs = W.card()
        fs.add(W.folder.appending(path: ".DSC00001.xmp.photox-next").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        #expect(await q.resolve(W.location(), .applyLeftover))
        await q.idle()
        let onDisk = try #require(try W.fields(fs))
        #expect(onDisk == SidecarFields(rating: "3", label: "Red"))
        #expect(await q.unconfirmed.isEmpty)
        let reopened = try PendingScoresJournal(url: url)
        let left = reopened.records[W.location()]
        #expect(left == nil, "journal should be empty; left intent: \(String(describing: left?.intent))")
        if let left {
            #expect(left.replay(photo: Self.photo, onDisk: onDisk) != .write, "next open would silently write \(left.intent)")
        }
    }

    /// the temp is removed before the leftover's intent is journaled.
    @Test func applyingALeftoverJournalsItsIntentBeforeRemovingTheTemp() async throws {
        let url = try scratch()
        let fs = W.card()
        let temp = W.folder.appending(path: ".DSC00001.xmp.photox-next").path
        fs.add(temp, data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        fs.killAfter(.remove)   // the app dies right after the temp is removed
        #expect(await q.resolve(W.location(), .applyLeftover))
        await q.idle()
        #expect(fs.contents(temp) == nil, "temp is gone")
        // What a relaunch would find:
        // The applied 3★ survives: in the journal (a real crash stops here),
        // or on disk (the fake's "kill" lets the queue carry on and write it).
        let reopened = try PendingScoresJournal(url: url)
        let journaled = reopened.records[W.location()]?.intent.rating == .some("3")
        let onDisk = try W.fields(fs)?.rating == "3"
        #expect(journaled || onDisk, "the applied 3★ is neither in the journal nor on disk")
    }

    /// work arriving while the worker sleeps out another photo's retry delay waits for that delay.
    @Test func aPhotoQueuedDuringAnotherPhotosRetryDelayIsWrittenAtOnce() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        fs.failNext(.write, name: ".DSC00001.xmp.photox-next", code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.seconds(6)])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        while !fs.counts.writeSteps.contains("write .DSC00001.xmp.photox-next") { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))   // the worker is now in its retry sleep
        let start = ContinuousClock.now
        try await q.enqueue(W.five, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4)
        while try W.fields(fs, "DSC00002.xmp") != SidecarFields(rating: "5", label: "Green"),
              ContinuousClock.now - start < .seconds(8) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let took = ContinuousClock.now - start
        // Well under the 6 s delay: a busy simulator, with the model tests
        // running alongside, has taken 2.1 s; the bug waits the whole 6.
        #expect(took < .seconds(4), "second photo waited \(took)")
        await q.idle()
    }

    /// A journal whose file couldn't be opened refuses every change: none
    /// is queued or written without being kept first.
    @Test func aChangeThatCantBeJournaledIsRefusedNotQueued() async throws {
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .refusing(.init(code: EIO)), retryDelays: [])
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        }
        await q.idle()
        #expect(await q.unconfirmed.isEmpty)
        #expect(fs.counts.writeSteps.isEmpty)
    }

    /// after an append that failed part-way (disk full), the next record is glued to the torn line.
    @Test func aRecordSavedAfterATornAppendIsReadable() throws {
        let url = try scratch()
        let j = try PendingScoresJournal(url: url)
        try j.record(.label(.blue), at: W.location(), photo: Self.photo, baseline: .empty)
        // State after a write() that stored part of a line and then failed (ENOSPC): appendDurably
        // throws without touching needsNewline. Simulated by putting the fragment there.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("v1 0123456789abcdef {\"record\":{\"loc".utf8))
        try handle.close()
        // Space is back: this one is reported as saved.
        try j.record(.label(.purple), at: W.location("DSC00003.xmp"), photo: Self.photo, baseline: .empty)
        let reopened = try PendingScoresJournal(url: url)
        #expect(reopened.records[W.location("DSC00003.xmp")]?.intent == .label(.purple), "the saved record is unreadable after a relaunch")
    }

    /// a v1 line this build can't decode (valid checksum, unknown case) is deleted by compaction.
    @Test func compactionKeepsLinesItCantDecode() throws {
        let url = try scratch()
        let json = #"{"future":{"_0":{"x":1}}}"#
        let sum = SHA256.hash(data: Data(json.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        try Data("v1 \(sum) \(json)\n".utf8).write(to: url)
        let j = try PendingScoresJournal(url: url, compactAfter: 2)
        for stars in 1 ... 4 {
            try j.record(.rating(of: Score(rating: Rating(stars)!)), at: W.location(), photo: Self.photo, baseline: .empty)
        }
        #expect(try String(contentsOf: url, encoding: .utf8).contains(json), "an unreadable line was deleted")
    }

    /// a conflict found on a retry leaves attempts set; after Keep disk the next change has no retries left.
    @Test func theRetryBudgetIsResetAfterAConflict() async throws {
        let fs = W.card()
        fs.failNext(.read, name: "DSC00001.xmp", code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.zero])
        // Shown 2 stars, disk holds 4 Green: first attempt fails to read, the retry finds the conflict.
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "2"))
        await q.idle()
        let s1 = await q.statuses[W.location()]
        #expect(s1 == .changedElsewhere(onDisk: Self.green4, intended: SidecarFields(rating: "5")))
        let kept = await q.resolve(W.location(), .keepDisk(onDisk: Self.green4))
        #expect(kept)
        // One transient failure must still be retried (the budget is 1).
        fs.failNext(.write, code: EIO)
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        let s2 = await q.statuses[W.location()]
        #expect(s2 == nil, "status: \(String(describing: s2))")
    }

    /// the folder flush fails after the rename, and the same field changes before the retry.
    @Test func aFailedFlushThenANewValueIsNotAConflictWithOurOwnWrite() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.zero, .zero])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        try await q.enqueue(.rating(of: Score(rating: Rating(3)!)), at: W.location(), shownOnDisk: Self.green4)
        gate.release()
        await q.idle()
        let s = await q.statuses[W.location()]
        #expect(s == nil, "status: \(String(describing: s))")
        #expect(try W.fields(fs) == SidecarFields(rating: "3", label: "Green"))
    }
}
