import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

/// Regressions from the fifth review (each failed on an earlier version).
struct LeftoverRaceTests {
    typealias W = SidecarWriterTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let photo = JournalReplayTests.photo
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "pending.log")
    }
    private func leftoverCard() -> MemoryFileSystem {
        let fs = W.card()
        fs.add(W.folder.appending(path: ".DSC00001.xmp.photox-next").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        return fs
    }

    /// P1: a change enqueued while a (failing) Apply removal is in flight.
    @Test func changeEnqueuedDuringAFailedApplySurvives() async throws {
        let url = try scratch()
        let fs = leftoverCard()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        let gate = fs.hold(.remove)
        fs.failNext(.remove, code: EIO)
        #expect(await q.resolve(W.location(), .applyLeftover))
        await gate.reached()
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        gate.release()
        await q.idle()
        let pending = await q.unconfirmed[W.location()]
        #expect(pending?.label == .some("Blue"), "queue pending: \(String(describing: pending))")
        let journaled = try PendingScoresJournal(url: url).records[W.location()]?.intent
        #expect(journaled?.label == .some("Blue"), "journal: \(String(describing: journaled))")
    }

    /// P1, with the user setting the leftover's own value (3★) while the
    /// Apply's removal is in flight: the failed Apply's undo takes out only
    /// what the Apply added, never the user's tap.
    @Test func theLeftoversOwnValueTappedDuringAFailedApplySurvives() async throws {
        let url = try scratch()
        let fs = leftoverCard()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        let gate = fs.hold(.remove)
        fs.failNext(.remove, code: EIO)
        #expect(await q.resolve(W.location(), .applyLeftover))
        await gate.reached()
        try await q.enqueue(.rating(of: Score(rating: Rating(3)!)), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        gate.release()
        await q.idle()
        let pending = await q.unconfirmed[W.location()]
        #expect(pending == SidecarIntent(rating: .some("3"), label: .some("Red")), "queue pending: \(String(describing: pending))")
        let journaled = try PendingScoresJournal(url: url).records[W.location()]?.intent
        #expect(journaled == pending, "journal: \(String(describing: journaled))")
        // Tried again, the leftover is offered again; a Discard of it now
        // keeps the 3★: it's the user's.
        await q.retryWaiting()
        await q.idle()
        guard case .leftover? = await q.statuses[W.location()] else { Issue.record("expected the leftover again"); return }
        #expect(await q.resolve(W.location(), .discardLeftover))
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "3", label: "Red"))
    }

    /// The temp file is replaced (another device's interrupted write)
    /// between the user seeing it and the worker acting on their choice:
    /// the new one is shown instead; nothing of it is applied or removed.
    @Test(arguments: [true, false]) func aLeftoverReplacedBeforeTheChoiceIsShownAgain(apply: Bool) async throws {
        let url = try scratch()
        let fs = leftoverCard()
        let temp = W.folder.appending(path: ".DSC00001.xmp.photox-next").path
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        guard case .leftover(let shown, _)? = await q.statuses[W.location()] else { Issue.record("expected a leftover"); return }
        #expect(shown.intended == SidecarFields(rating: "3", label: "Green"))
        let other = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8)
        fs.add(temp, data: other)
        #expect(await q.resolve(W.location(), apply ? .applyLeftover : .discardLeftover))
        await q.idle()
        guard case .leftover(let now, _)? = await q.statuses[W.location()] else { Issue.record("expected it shown again"); return }
        #expect(now.intended == SidecarFields(rating: "1", label: "Green"))
        #expect(fs.contents(temp) == other, "not removed")
        #expect(try W.fields(fs) == Self.green4, "nothing written")
        #expect(await q.unconfirmed[W.location()] == .label(.red))
        #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == .label(.red), "nothing of it journaled")
        // Decided on as shown now, it goes ahead.
        #expect(await q.resolve(W.location(), apply ? .applyLeftover : .discardLeftover))
        await q.idle()
        #expect(fs.contents(temp) == nil)
        #expect(try W.fields(fs) == SidecarFields(rating: apply ? "1" : "4", label: "Red"))
    }

    /// P2: the card goes away during the Apply removal, so the "still there?" check throws.
    @Test func discardAfterAnApplyThatFailedWithTheCardGoneDoesntWriteTheLeftover() async throws {
        let fs = leftoverCard()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        let folder = W.folder.path
        fs.beforeNext(.remove) { $0.fail(folder, with: FileSystemError(.open, name: "100MSDCF", code: ENOENT)) }
        #expect(await q.resolve(W.location(), .applyLeftover))
        await q.idle()
        fs.clearFailures()
        await q.retryWaiting()
        await q.idle()
        #expect(await q.resolve(W.location(), .discardLeftover))
        await q.idle()
        let final = try W.fields(fs)
        #expect(final == SidecarFields(rating: "4", label: "Red"))
    }

    /// P3: same as P1 but the user chose Discard.
    @Test func changeEnqueuedDuringAFailedDiscardSurvives() async throws {
        let url = try scratch()
        let fs = leftoverCard()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        let gate = fs.hold(.remove)
        fs.failNext(.remove, code: EIO)
        #expect(await q.resolve(W.location(), .discardLeftover))
        await gate.reached()
        try await q.enqueue(.rating(of: Score(rating: Rating(5)!)), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        gate.release()
        await q.idle()
        let pending = await q.unconfirmed[W.location()]
        #expect(pending?.rating == .some("5"), "queue pending: \(String(describing: pending))")
        let journaled = try PendingScoresJournal(url: url).records[W.location()]?.intent
        #expect(journaled?.rating == .some("5"), "journal: \(String(describing: journaled))")
    }
}
