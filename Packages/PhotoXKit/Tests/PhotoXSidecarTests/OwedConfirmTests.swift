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
        #expect(await q.unconfirmed[W.location()] == nil, "settled in the queue")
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

    /// 5★, then Red while it's being written. The 5★ is verified but its
    /// confirm is owed; before Red is written another app sets 3★ Red, so
    /// Red is already there. Confirmed in order, nothing is left: the 5★
    /// is never written again over the other app's 3★.
    @Test func confirmsOwedForAPhotoAreSettledInOrder() async throws {
        let fs = card()
        let appends = Mutex(0)
        let threeRed = Data(SidecarCorpus.mac.replacingOccurrences(of: "<xmp:Rating>4</xmp:Rating>", with: "<xmp:Rating>3</xmp:Rating>")
            .replacingOccurrences(of: "<xmp:Label>Green</xmp:Label>", with: "<xmp:Label>Red</xmp:Label>").utf8)
        let path = W.folder.appending(path: "DSC00001.xmp").path
        // 1: 5★. 2: Red. 3: the 5★'s confirm, 4: the drain's retry of it
        // (fail; the other app changes the sidecar meanwhile).
        let journal = try PendingScoresJournal(url: url, faults: { step in
            guard step == .appendWrite else { return nil }
            return appends.withLock { n in
                n += 1
                if n == 4 { fs.add(path, data: threeRed) }
                return n == 3 || n == 4 ? EIO : nil
            }
        })
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: journal, retryDelays: [])
        let gate = fs.hold(.rename)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: J.photo)
        await gate.reached()
        try await q.enqueue(Self.red, at: W.location(), shownOnDisk: Self.green4, photo: J.photo)
        gate.release()
        await q.idle()
        #expect(appends.withLock { $0 } >= 4, "the faults ran")
        #expect(try W.fields(fs) == SidecarFields(rating: "3", label: "Red"), "the other app's 3★ stays")
        #expect(await q.unconfirmed.isEmpty)
        #expect(await q.statuses.isEmpty)
        #expect(await q.owedConfirms.isEmpty)
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A leftover's Apply journals what the interrupted write meant; the
    /// worker pays an owed confirm first (the drain's own try failed), or,
    /// if it can't, the Apply is refused: the temp file stays, nothing of it
    /// is queued or journaled, and the queue and journal still agree.
    @Test(arguments: [false, true]) func anApplyPaysAnOwedConfirmFirstOrIsRefused(payFails: Bool) async throws {
        // 1: Red on DSC00002 (finds the leftover). 2: 5★ on DSC00001; 3, 4:
        // its confirm and the drain's retry fail. 5: the drain's try after
        // Apply fails. 6: the Apply's own payment (fails too, or not).
        appends.fail(payFails ? [3, 4, 5, 6] : [3, 4, 5])
        let fs = card()
        let temp = W.folder.appending(path: ".DSC00002.xmp.photox-next").path
        fs.add(temp, data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let second = W.location("DSC00002.xmp")
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try journal(), retryDelays: [])
        try await q.enqueue(Self.red, at: second, shownOnDisk: Self.green4, photo: Self.second)
        await q.idle()
        guard case .leftover? = await q.statuses[second] else { Issue.record("expected a leftover"); return }
        try await writeWithConfirmOwed(q)
        #expect(await q.owedConfirms[W.location()] != nil)
        #expect(await q.resolve(second, .applyLeftover))
        await q.idle()
        let saved = try PendingScoresJournal(url: url).records
        if payFails {
            guard case .failed? = await q.statuses[second] else { Issue.record("expected the Apply refused"); return }
            #expect(fs.contents(temp) != nil, "the temp file stays")
            #expect(await q.unconfirmed[second] == Self.red, "nothing of the leftover queued")
            #expect(saved[second]?.intent == Self.red, "nor journaled")
            // The drain paid it as soon as the journal took a line again.
            #expect(await q.owedConfirms.isEmpty && saved[W.location()] == nil)
            #expect(try W.fields(fs, "DSC00002.xmp") == Self.green4)
        } else {
            #expect(await q.owedConfirms.isEmpty)
            #expect(saved.isEmpty, "paid, then the Apply's change written and confirmed")
            #expect(fs.contents(temp) == nil)
            #expect(try W.fields(fs, "DSC00002.xmp") == SidecarFields(rating: "3", label: "Red"))
        }
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
    }
}
