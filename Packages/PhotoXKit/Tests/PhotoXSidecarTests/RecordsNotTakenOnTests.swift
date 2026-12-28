import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXSidecar

/// What a screen lists for folders not open (records the queue didn't
/// take on), and why every change is refused once saving stopped.
struct RecordsNotTakenOnTests {
    typealias W = SidecarWriterTests
    typealias J = JournalReplayTests

    let url: URL

    init() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-nottaken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appending(path: "pending.log")
    }

    /// Leaves 5★ unwritten for each of `names` (the card was elsewhere).
    func leaveUnwritten(_ fs: MemoryFileSystem, _ names: [String] = ["DSC00001.xmp"]) async throws {
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        for (i, name) in names.enumerated() {
            let photo = PhotoCheck(captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1 + i,
                                                            subsecondDigits: "42"), imageSize: 100)
            try await q.enqueue(W.five, at: W.location(name), shownOnDisk: J.green4, photo: photo)
        }
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
    }

    func queue(_ fs: MemoryFileSystem) throws -> SidecarWriteQueue {
        SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
    }

    /// An earlier session's change for a folder not opened since is listed,
    /// with what it would set; once the folder opens, replay takes it on
    /// (its photo's now), and once it's written it's gone.
    @Test func anEarlierSessionsChangeIsListedUntilItsFolderOpens() async throws {
        let fs = W.card()
        try await leaveUnwritten(fs)
        let q = try queue(fs)
        let listed = await q.recordsNotTakenOn
        #expect(listed.map(\.location) == [W.location()])
        #expect(listed.first?.intent == W.five)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (J.photo, J.green4)])
        #expect(await q.recordsNotTakenOn.isEmpty, "taken on by the replay")
        await q.idle()
        #expect(await q.recordsNotTakenOn.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A change the queue holds (here failing: the card is another one) is
    /// its photo's, shown with it, never in this list.
    @Test func aChangeTheQueueHoldsIsNotListed() async throws {
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = try queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        guard case .failed? = await q.statuses[W.location()] else {
            Issue.record("expected a failed write")
            return
        }
        #expect(await q.recordsNotTakenOn.isEmpty)
        #expect(try PendingScoresJournal(url: url).records[W.location()] != nil, "journaled")
    }

    /// A change replay left for the user (another photo has the name now)
    /// stays listed: the queue never takes it on.
    @Test func aChangeLeftForTheUserStaysListed() async throws {
        let fs = W.card()
        try await leaveUnwritten(fs)
        let q = try queue(fs)
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (OwedConfirmTests.second, J.green4)])
        #expect(left.differentPhoto.map(\.location) == [W.location()])
        await q.idle()
        #expect(await q.recordsNotTakenOn.map(\.location) == [W.location()])
    }

    /// The user discards what was listed; the folder opened meanwhile and
    /// replay took one on: that one stays, with its photo, and is written.
    @Test func aDiscardKeepsARecordTakenOnSinceItWasListed() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        try await leaveUnwritten(fs, ["DSC00001.xmp", "DSC00002.xmp"])
        let q = try queue(fs)
        let listed = await q.recordsNotTakenOn
        #expect(listed.map(\.location) == [W.location(), W.location("DSC00002.xmp")], "by name")
        // DSC00001's folder opens before the Discard lands.
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (J.photo, J.green4)])
        let gone = try await q.discardJournalRecords(listed)
        #expect(gone == [W.location("DSC00002.xmp")])
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"), "the one taken on is written")
        #expect(try W.fields(fs, "DSC00002.xmp") == J.green4, "the discarded one isn't")
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(await q.recordsNotTakenOn.isEmpty)
    }

    /// A Discard acts on the change as it was shown: one that's another
    /// change now (a tap in another window meanwhile) stays, and is listed
    /// as it is now.
    @Test func aDiscardKeepsARecordChangedSinceItWasShown() async throws {
        let fs = W.card()
        try await leaveUnwritten(fs)
        let q = try queue(fs)
        let current = try #require(await q.recordsNotTakenOn.first)
        var shown = current
        shown.intent = .label(.red)
        #expect(try await q.discardJournalRecords([shown]).isEmpty)
        #expect(await q.recordsNotTakenOn == [current], "still listed, as it is")
        #expect(try await q.discardJournalRecords([current]) == [W.location()])
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A verified write whose confirm the journal owes (its storage failed)
    /// is on disk: the queue let its photo go, and it isn't listed, though
    /// the journal file still holds the record.
    @Test func aWriteWhoseConfirmIsOwedIsNotListed() async throws {
        let appends = Mutex(0)
        let journal = try PendingScoresJournal(url: url, faults: { step in
            guard step == .appendWrite else { return nil }
            return appends.withLock { n in
                n += 1
                return n >= 2 ? EIO : nil
            }
        })
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: journal, retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        #expect(await q.owedConfirms[W.location()] != nil, "the confirm is owed")
        await q.forgetSettled(in: W.folder, on: W.volume)
        #expect(try PendingScoresJournal(url: url).records[W.location()] != nil, "the file still holds it")
        #expect(await q.recordsNotTakenOn.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
    }

    /// Saving stops inside the queue's own work (a verified write's confirm
    /// can't be appended nor taken back out): nothing is thrown to the app,
    /// and the queue says so.
    @Test func aJournalThatStopsInTheWorkerSaysSo() async throws {
        let appends = Mutex(0)
        let journal = try PendingScoresJournal(url: url, faults: { step in
            appends.withLock { n in
                if step == .appendWrite { n += 1 }
                return n >= 2 && [.appendWrite, .truncate, .compactWrite].contains(step) ? EIO : nil
            }
        })
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: journal, retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"), "the write itself is done")
        #expect(await q.journalRefusal?.stopped == true)
    }

    /// A journal that couldn't be opened refuses every change: the queue
    /// says why, so a screen can keep showing it.
    @Test func aJournalThatCouldntOpenIsARefusal() async {
        let q = SidecarWriteQueue(fs: W.card(), host: RecordingHost(), journal: .refusing(.init(code: EACCES)), retryDelays: [])
        #expect(await q.journalRefusal == PendingScoresJournal.Failure(code: EACCES))
    }

    /// An append fails and can't be taken back out of the file nor the file
    /// rewritten: saving stops for the session, and the queue keeps saying
    /// so (with every later change refused), even once storage is back.
    @Test func aJournalThatStopsSavingSaysSoUntilRestart() async throws {
        let failing = Mutex(false)
        let journal = try PendingScoresJournal(url: url, faults: { step in
            failing.withLock { $0 } && [.appendWrite, .truncate, .compactWrite].contains(step) ? EIO : nil
        })
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: journal, retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        #expect(await q.journalRefusal == nil)
        failing.withLock { $0 = true }
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await q.enqueue(.label(.red), at: W.location("DSC00002.xmp"), shownOnDisk: J.green4, photo: OwedConfirmTests.second)
        }
        #expect(await q.journalRefusal?.stopped == true)
        failing.withLock { $0 = false }
        await #expect(throws: PendingScoresJournal.Failure(code: EIO, stopped: true)) {
            try await q.enqueue(.label(.red), at: W.location("DSC00002.xmp"), shownOnDisk: J.green4, photo: OwedConfirmTests.second)
        }
        #expect(await q.journalRefusal?.stopped == true, "until PhotoX restarts")
        #expect(try W.fields(fs, "DSC00002.xmp") == J.green4, "nothing written for a refused change")
    }

    /// A folder opened for its photos doesn't show its clips: their unsaved
    /// changes are neither dropped nor said to be about missing photos, and
    /// opening it for its videos writes them.
    @Test(arguments: [true, false]) func whatThisOpeningDoesntShowIsLeftAlone(relaunched: Bool) async throws {
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        var q = try queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        let held = await q.statuses
        #expect(held.count == 1)
        if relaunched { q = try queue(fs) }
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: [:], notShown: ["dsc00001.xmp"])
        #expect(left.differentPhoto.isEmpty && left.unidentified.isEmpty && left.unreadableSidecar.isEmpty)
        #expect(await q.statuses == (relaunched ? [:] : held))
        #expect(await q.recordsNotTakenOn.count == (relaunched ? 1 : 0), "listed for the user after a relaunch")
        fs.setVolume(W.volume, for: W.folder.path)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (J.photo, J.green4)])
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        // Gone from the folder: not hidden, so said to be missing.
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: J.green4, photo: J.photo)
        await q.idle()
        #expect(await q.replayJournal(in: W.folder, on: W.volume, current: [:]).differentPhoto.count == 1)
    }

    /// A clip's record without its ID (an earlier build rewrote it) is taken
    /// on, and the next change joins it; another clip's never does.
    @Test func aRecordWithoutTheClipsIDIsStillItsOwn() async throws {
        func check(_ id: String?) -> PhotoCheck { PhotoCheck(captureTime: J.shot, imageSize: 100, clipID: id) }
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let journal = try PendingScoresJournal(url: url)
        try journal.record(W.five, at: W.location(), photo: check(nil), baseline: J.green4)
        #expect(throws: Never.self) { try journal.record(W.five, at: W.location(), photo: check("a"), baseline: J.green4) }
        let q = try queue(fs)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (check("a"), J.green4)])
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: J.green4, photo: check("a"))
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        await q.retryWaiting()
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Blue"))

        let other = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await other.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: check("a"))
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await other.enqueue(W.five, at: W.location(), shownOnDisk: J.green4, photo: check("b"))
        }
    }
}
