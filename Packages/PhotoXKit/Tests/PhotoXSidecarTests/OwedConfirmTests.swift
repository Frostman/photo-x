import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXSidecar

/// A verified write whose confirm the journal couldn't take (its storage
/// failed): the confirm is owed. It's paid before any later change to the
/// journal, which is refused if it can't be; and the stale record is never
/// written again in the session, even over a sidecar set back meanwhile.
struct OwedConfirmTests {
    typealias W = SidecarWriterTests
    typealias J = JournalReplayTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let second = PhotoCheck(captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 2,
                                                            subsecondDigits: "10"), imageSize: 100)
    static let red = SidecarIntent.label(.red)

    let url: URL
    /// Journal appends so far, and which ones fail (1-based).
    final class Appends: Sendable {
        let state = Mutex((count: 0, failing: Set<Int>()))
        func fail(_ failing: Set<Int>) { state.withLock { $0.failing = failing } }
    }
    let appends = Appends()

    init() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-owed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appending(path: "pending.log")
    }

    func journal() throws -> PendingScoresJournal {
        let appends = self.appends
        return try PendingScoresJournal(url: url, faults: { step in
            guard step == .appendWrite else { return nil }
            return appends.state.withLock { a in
                a.count += 1
                return a.failing.contains(a.count) ? EIO : nil
            }
        })
    }

    func card() -> MemoryFileSystem {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        return fs
    }

    /// 5★ written and verified; its confirm (the second append) fails, and
    /// so does the worker's retry of it right after (the third).
    func writeWithConfirmOwed(_ q: SidecarWriteQueue) async throws {
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: J.photo)
        await q.idle()
        #expect(await q.unconfirmed.isEmpty, "settled in the queue")
        #expect(try PendingScoresJournal(url: url).records[W.location()] != nil, "the journal still holds it")
    }

    @Test func anOwedConfirmIsPaidBeforeTheNextChange() async throws {
        appends.fail([2, 3])
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try journal(), retryDelays: [])
        try await writeWithConfirmOwed(q)
        try await q.enqueue(Self.red, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4, photo: Self.second)
        #expect(try PendingScoresJournal(url: url).records[W.location()] == nil, "paid before the tap was journaled")
        await q.idle()
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(try W.fields(fs, "DSC00002.xmp") == SidecarFields(rating: "4", label: "Red"))
    }

    /// While the owed confirm can't be paid, a tap is refused (as any tap
    /// the journal can't take): nothing queued, nothing written.
    @Test func aTapIsRefusedWhileAConfirmIsOwed() async throws {
        appends.fail([2, 3, 4])
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try journal(), retryDelays: [])
        try await writeWithConfirmOwed(q)
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await q.enqueue(Self.red, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4, photo: Self.second)
        }
        await q.idle()
        #expect(await q.unconfirmed.isEmpty)
        #expect(try W.fields(fs, "DSC00002.xmp") == Self.green4)
        // Storage back: the next tap pays it first, then goes ahead.
        try await q.enqueue(Self.red, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4, photo: Self.second)
        await q.idle()
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(try W.fields(fs, "DSC00002.xmp") == SidecarFields(rating: "4", label: "Red"))
    }

    /// The folder opened again while the confirm is still owed, after
    /// another app set the sidecar back to what the 5★ was made over: the
    /// stale record isn't taken for an unwritten change.
    @Test func anOwedConfirmIsNeverWrittenAgainWhenTheFolderOpens() async throws {
        appends.fail(Set(2 ... 100))
        let fs = card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try journal(), retryDelays: [])
        try await writeWithConfirmOwed(q)
        fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: W.oldSidecar)
        let creates = fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count
        await q.forgetSettled(in: W.folder, on: W.volume)
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        await q.idle()
        #expect(left == SidecarWriteQueue.ReplayLeftovers())
        #expect(await q.unconfirmed.isEmpty)
        #expect(fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count == creates, "nothing written")
        #expect(try W.fields(fs) == Self.green4, "the other app's sidecar stays")
    }
}
