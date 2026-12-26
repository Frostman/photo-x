import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXSidecar

/// A relaunch: a new queue over the same journal file picks up what wasn't written.
struct JournalReplayTests {
    typealias W = SidecarWriterTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    /// When DSC00001 was shot (every camera photo has its capture time).
    static let shot = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1, subsecondDigits: "42")
    static let photo = PhotoCheck(captureTime: shot, imageSize: 100)
    /// A photo whose size or header couldn't be read.
    static let unidentified = PhotoCheck(captureTime: nil, imageSize: -1)

    private func journalURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "pending.log")
    }

    /// Leaves 5★ unwritten in the journal at `url` (the card was elsewhere).
    private func leaveUnwritten(_ url: URL, _ fs: MemoryFileSystem, photo: PhotoCheck = photo) async throws {
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: photo)
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
    }

    @Test func anUnwrittenChangeIsWrittenAfterARelaunch() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)])
        #expect(kept == SidecarWriteQueue.ReplayLeftovers())
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    @Test func aChangeAlreadyOnDiskIsForgotten() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, SidecarFields(rating: "5", label: "Green"))])
        await q.idle()
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(fs.counts.writeSteps.filter { $0.hasPrefix("create") }.isEmpty, "nothing written")
    }

    @Test func aSidecarChangedMeanwhileAsksTheUser() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        // Another app set 1★ before the folder was opened again.
        let changed = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8)
        fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: changed)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, SidecarFields(rating: "1", label: "Green"))])
        await q.idle()
        #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: SidecarFields(rating: "1", label: "Green"),
                                                                    intended: SidecarFields(rating: "5", label: "Green")))
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == changed)
    }

    /// The user's Apply for a change that couldn't be matched for certain
    /// still goes through every check: a sidecar changed since asks again,
    /// a main file that can't be read now is never written, and a record
    /// the queue already holds isn't taken twice.
    @Test func anAppliedEarlierChangeIsStillChecked() async throws {
        let made = PhotoCheck(captureTime: Self.shot, imageSize: PhotoCheck.unknownSize)
        // The sidecar changed since: a conflict, nothing written.
        do {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: made)
            let changed = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8)
            fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: changed)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            let onDisk = SidecarFields(rating: "1", label: "Green")
            let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, onDisk)])
            #expect(kept.unidentified.map(\.location) == [W.location()])
            #expect(try await q.applyEarlier(W.location(), photo: Self.photo, mainFile: .unchecked))
            #expect(try await !q.applyEarlier(W.location(), photo: Self.photo, mainFile: .unchecked), "already taken on")
            await q.idle()
            #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: onDisk, intended: SidecarFields(rating: "5", label: "Green")))
            #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == changed)
            #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five, "kept until the user decides")
        }
        // The photo's file can't be read now: never written.
        do {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: made)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (made, Self.green4)], mainFiles: [:])
            #expect(try await q.applyEarlier(W.location(), photo: made, mainFile: .unknown))
            await q.idle()
            guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else {
                Issue.record("expected a failure that waits for the file"); return
            }
            #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
            #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five)
        }
        // Certainly another photo's (another capture time): never taken on.
        do {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: made)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            let other = PhotoCheck(captureTime: CaptureTime(year: 2027, month: 1, day: 1, hour: 0, minute: 0, second: 0), imageSize: 100)
            #expect(try await !q.applyEarlier(W.location(), photo: other, mainFile: .unchecked))
            #expect(try PendingScoresJournal(url: url).records[W.location()]?.photo == made)
        }
        // Two photos' changes merged at load: only discarded, never applied.
        do {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: PendingScoresJournal.unmatchable)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            #expect(try await !q.applyEarlier(W.location(), photo: Self.photo, mainFile: .unchecked))
        }
        // No such record: nothing taken on.
        let q = SidecarWriteQueue(fs: W.card(), host: RecordingHost(), journal: try PendingScoresJournal(url: try journalURL()), retryDelays: [])
        #expect(try await !q.applyEarlier(W.location(), photo: Self.photo, mainFile: .unchecked))
        #expect(await q.statuses.isEmpty)
    }

    /// The demo's End: its folder's changes go, queued or journaled, and
    /// nothing is written there afterwards; other folders keep theirs.
    @Test func discardingAFolderDropsItsChangesOnly() async throws {
        let url = try journalURL()
        let fs = W.card()
        let other = URL(fileURLWithPath: "/card/DCIM/101MSDCF")
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: other.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let otherLocation = SidecarLocation(folder: other, volume: W.volume, sidecarName: "DSC00001.xmp")
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        try await q.enqueue(W.five, at: otherLocation, shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        #expect(await q.statuses.count == 2, "both failed: the card is elsewhere")

        let events = Task { () -> [SidecarWriteQueue.Event] in
            var seen: [SidecarWriteQueue.Event] = []
            for await e in q.events where e.location == W.location() {
                seen.append(e)
                if case .written = e.status { break }
            }
            return seen
        }
        #expect(try await q.discardFolder(W.folder))
        #expect(await q.statuses.keys.map(\.self) == [otherLocation])
        // The app hears it's settled: no unsaved banner left for it.
        let last = await events.value.last
        #expect(last?.status == .written(Self.green4) && last?.pending.isEmpty == true)
        #expect(try Array(PendingScoresJournal(url: url).records.keys) == [otherLocation])
        // The card is back: only the other folder is written.
        fs.setVolume(W.volume, for: W.folder.path)
        await q.retryWaiting()
        await q.idle()
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
    }

    @Test func discardingAFolderDropsAnEarlierSessionsRecords() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        #expect(try PendingScoresJournal(url: url).records.count == 1)
        #expect(await q.journaledFolders == [W.folder])
        #expect(try await q.discardFolder(W.folder))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(await q.journaledFolders.isEmpty)
    }

    @Test func aDifferentPhotoUnderTheSameNameIsNeverWritten() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let other = PhotoCheck(captureTime: nil, imageSize: 999)
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (other, Self.green4)])
        await q.idle()
        #expect(kept.differentPhoto.map(\.location) == [W.location()])
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
        #expect(try PendingScoresJournal(url: url).records.count == 1, "kept until the user discards it")
        try await q.discardJournalRecords([W.location()])
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A change for the same photo that reaches the queue before the
    /// folder's replay takes the earlier session's change on with it: both
    /// are written this session, and replay doesn't skip the earlier one.
    @Test func aChangeBeforeTheReplayTakesTheEarlierChangeOn() async throws {
        let url = try journalURL()
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let earlier = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await earlier.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await earlier.idle()
        fs.setVolume(W.volume, for: W.folder.path)

        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)])
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// Leaves `intent` unwritten in the journal at `url`, made on 4★ Green.
    private func leaveUnwritten(_ intent: SidecarIntent, _ url: URL, _ fs: MemoryFileSystem) async throws {
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(intent, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
    }

    private func sidecar(_ rating: String, _ label: String) -> Data {
        Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">\(rating)<").replacingOccurrences(of: ">Green<", with: ">\(label)<").utf8)
    }

    /// Before the replay, the same field changed again: the newer value wins.
    @Test func aChangeBeforeTheReplayToTheSameFieldWins() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(.rating(of: Score(rating: Rating(3)!)), url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// Before the replay, with the sidecar changed elsewhere since the
    /// earlier change: a conflict for the user, both changes pending,
    /// nothing written.
    @Test func aChangeBeforeTheReplayOverAChangedSidecarIsAConflict() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(.label(.red), url, fs)
        let other = sidecar("1", "Green")
        fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: other)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "1", label: "Green"), photo: Self.photo)
        await q.idle()
        #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: SidecarFields(rating: "1", label: "Green"),
                                                                    intended: SidecarFields(rating: "5", label: "Red")))
        #expect(await q.unconfirmed[W.location()] == SidecarIntent(rating: .some("5"), label: .some("Red")))
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == other, "nothing written")
    }

    /// Before the replay, the earlier change turns out to be on disk (it
    /// landed but wasn't confirmed): a plain write, and the record goes.
    @Test func aChangeBeforeTheReplayOverAnEarlierChangeThatLandedIsWritten() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(.label(.red), url, fs)
        fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: sidecar("4", "Red"))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "4", label: "Red"), photo: Self.photo)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no false conflict")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// Replay left the change waiting for an unreadable sidecar; once it
    /// can be read, a change takes the earlier one on with it.
    @Test func aChangeAfterAnUnreadableSidecarCanBeReadTakesTheEarlierChangeOn() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(.label(.red), url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, nil)])
        #expect(kept.unreadableSidecar.map(\.location) == [W.location()])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    @Test func aChangeWaitingOnAnUnreadableSidecarIsReported() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, nil)])
        #expect(kept.unreadableSidecar.map(\.location) == [W.location()])
        #expect(try PendingScoresJournal(url: url).records.count == 1)
    }

    /// A change for another photo under the same name is refused: it
    /// neither merges into the earlier photo's record nor replaces it.
    @Test func aNewChangeForAnotherPhotoNeverReplacesItsRecord() throws {
        let url = try journalURL()
        let j = try PendingScoresJournal(url: url)
        try j.record(W.five, at: W.location(), photo: Self.photo, baseline: Self.green4)
        let newPhoto = PhotoCheck(captureTime: nil, imageSize: 999)
        #expect(throws: PendingScoresJournal.Failure.self) {
            try j.record(.label(.red), at: W.location(), photo: newPhoto, baseline: .empty)
        }
        let r = try #require(try PendingScoresJournal(url: url).records[W.location()])
        #expect(r.photo == Self.photo && r.intent == W.five && r.baseline == Self.green4, "the earlier change is kept as it was")
    }

    /// The photo under the name now couldn't be identified (its size or
    /// header couldn't be read): the earlier change is kept for later,
    /// neither written nor reported as another photo's.
    @Test func aChangeForAPhotoThatCantBeIdentifiedNowIsKept() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.unidentified, Self.green4)])
        await q.idle()
        #expect(kept.differentPhoto.isEmpty, "not called another photo's")
        #expect(kept.unidentified.map(\.location) == [W.location()])
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
        #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five)
    }

    /// A record is written by itself only to the same photo for certain:
    /// capture time and size both known and equal. With either unknown, on
    /// either side, it's left for the user (`unidentified`); either one
    /// known on both sides and different: another photo. A recorded size of
    /// 0 (earlier builds, after a failed lookup) counts as unknown.
    @Test func aRecordIsWrittenOnlyToThePhotoItsCertainlyFor() {
        let t = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1, subsecondDigits: "42")
        let t2 = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1, subsecondDigits: "43")
        func replay(_ made: PhotoCheck, _ now: PhotoCheck) -> PendingScore.Replay {
            PendingScore(location: W.location(), photo: made, intent: W.five, baseline: Self.green4, updated: Date())
                .replay(photo: now, onDisk: Self.green4)
        }
        let known = PhotoCheck(captureTime: t, imageSize: 100)
        #expect(replay(PhotoCheck(captureTime: t, imageSize: -1), known) == .unidentified, "size unknown then, same capture time")
        #expect(replay(PhotoCheck(captureTime: t, imageSize: 0), known) == .unidentified, "an earlier build's unread size")
        #expect(replay(known, PhotoCheck(captureTime: t, imageSize: -1)) == .unidentified, "size unknown now, same capture time")
        #expect(replay(PhotoCheck(captureTime: nil, imageSize: 100), PhotoCheck(captureTime: nil, imageSize: 100)) == .unidentified,
                "the same size alone (uncompressed RAW files all have one)")
        #expect(replay(known, PhotoCheck(captureTime: nil, imageSize: 100)) == .unidentified, "no capture time now")
        #expect(replay(PhotoCheck(captureTime: nil, imageSize: 100), known) == .unidentified, "no capture time then")
        #expect(replay(PhotoCheck(captureTime: nil, imageSize: 100), PhotoCheck(captureTime: t, imageSize: 101)) == .differentPhoto)
        #expect(replay(PhotoCheck(captureTime: t, imageSize: -1), PhotoCheck(captureTime: t2, imageSize: 100)) == .differentPhoto)
        #expect(replay(PhotoCheck(captureTime: nil, imageSize: -1), known) == .unidentified, "neither known: never")
        #expect(replay(PhotoCheck(captureTime: nil, imageSize: 0), PhotoCheck(captureTime: nil, imageSize: 0)) == .unidentified)
        #expect(replay(known, PhotoCheck(captureTime: nil, imageSize: -1)) == .unidentified)
        #expect(replay(known, known) == .write)
        #expect(replay(known, PhotoCheck(captureTime: t, imageSize: 101)) == .differentPhoto)
    }

    /// Size unknown when the change was made, capture time known: not
    /// certain, so it's left for the user, and a tap can't drop it. Applied
    /// by the user, it's that photo's and written; a tap then merges into it.
    @Test func aChangeMadeWithoutTheSizeIsWrittenOnlyOnceTheUserApplies() async throws {
        let t = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1)
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs, photo: PhotoCheck(captureTime: t, imageSize: -1))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let now = PhotoCheck(captureTime: t, imageSize: 100)
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (now, Self.green4)])
        await q.idle()
        #expect(kept.unidentified.map(\.location) == [W.location()])
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written by itself")
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: now)
        }
        #expect(try await q.applyEarlier(W.location(), photo: now, mainFile: .unchecked))
        #expect(try PendingScoresJournal(url: url).records[W.location()]?.photo == now, "it's that photo's now")
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: now)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// An earlier build's record with size 0 (its lookup had failed): left
    /// for the user; once applied, the next tap on the photo (now with its
    /// real size) joins it, and both are written.
    @Test func aSizeZeroRecordIsWrittenOnceTheUserAppliesIt() async throws {
        let t = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1)
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs, photo: PhotoCheck(captureTime: t, imageSize: 0))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let now = PhotoCheck(captureTime: t, imageSize: 100)
        let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (now, Self.green4)])
        #expect(kept.unidentified.map(\.location) == [W.location()])
        #expect(try await q.applyEarlier(W.location(), photo: now, mainFile: .unchecked))
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: now)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
        #expect(!PhotoCheck(captureTime: t, imageSize: 0).isKnown, "a size of 0 is never a known size")
    }

    /// DSC00001.ARW as `W.card()` has it.
    static let arw = FileFingerprint(name: "DSC00001.ARW", size: 100, modificationTimeNanos: 1_700_000_000_000_000_000)

    /// The frame deleted and reshot under the same name: another file, with
    /// the same size (an uncompressed RAW) or not.
    private func reshoot(_ fs: MemoryFileSystem, sameSize: Bool = false) {
        fs.add(W.folder.appending(path: "DSC00001.ARW").path, data: Data(repeating: 2, count: sameSize ? 100 : 120),
               modificationTimeNanos: 1_700_000_000_000_000_000 + 10_000_000_000)
    }

    private func creates(_ fs: MemoryFileSystem) -> Int { fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count }

    /// The card was pulled with a change unwritten, the frame reshot under
    /// the same name, the card put back with the app still open. Try again
    /// checks the photo before writing: another file now, so nothing is
    /// written, and Retry all leaves it. Opening the folder again lets it
    /// go: listed for the user as after a relaunch, the photo showing
    /// what's on disk.
    @Test(arguments: [false, true])
    func aReshotFrameNeverGetsTheOldPhotosChange(sameSize: Bool) async throws {
        let url = try journalURL()
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        guard case .failed(.wrongVolume, _)? = await q.statuses[W.location()] else { Issue.record("expected the card gone"); return }
        reshoot(fs, sameSize: sameSize)
        fs.setVolume(W.volume, for: W.folder.path)

        await q.retryWaiting()
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected another photo"); return }
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
        #expect(creates(fs) == 0)
        await q.retryWaiting()
        await q.idle()
        #expect(creates(fs) == 0, "Retry all leaves it for a reopen")

        let log = SidecarWriteQueueTests.StatusLog(q, W.location())
        let reshot = PhotoCheck(captureTime: CaptureTime(year: 2026, month: 12, day: 6, hour: 9, minute: 0, second: 0),
                                imageSize: sameSize ? 100 : 120)
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (reshot, Self.green4)])
        await q.idle()
        #expect(left.differentPhoto.map(\.location) == [W.location()])
        #expect(await q.statuses.isEmpty, "the queue let it go")
        await log.wait(for: ["written"])
        #expect(log.statuses.last == .written(Self.green4), "the photo shows what's on disk")
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
        #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five, "kept for the user")
    }

    /// Pulled by accident and put back: Try again writes it (the photo
    /// checked first).
    @Test func tryAgainAfterAPullWritesTheSamePhoto() async throws {
        let url = try journalURL()
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        await q.retryWaiting()
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(fs.counts.writeSteps.contains("stat DSC00001.ARW"), "checked")
    }

    /// Opening the folder again retries its waiting failures (the photo
    /// checked first), without Retry all.
    @Test func reopeningAFolderRetriesItsFailures() async throws {
        let url = try journalURL()
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        guard case .failed(.wrongVolume, _)? = await q.statuses[W.location()] else { Issue.record("expected the card gone"); return }
        fs.setVolume(W.volume, for: W.folder.path)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)],
                              mainFiles: ["DSC00001.xmp": Self.arw])
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
    }

    /// Opening the folder again leaves a conflict or a leftover waiting for
    /// the user; only failures are retried.
    @Test(arguments: [false, true])
    func aConflictOrLeftoverStaysAcrossAReopen(leftover: Bool) async throws {
        let fs = W.card()
        if leftover {
            fs.add(W.folder.appending(path: ".DSC00001.xmp.photox-next").path,
                   data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        }
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: try journalURL()), retryDelays: [])
        // A conflict: the app showed 2★, the sidecar holds 4★ Green.
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: leftover ? Self.green4 : SidecarFields(rating: "2"),
                            photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        let before = try #require(await q.statuses[W.location()])
        let steps = fs.counts.writeSteps
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)],
                              mainFiles: ["DSC00001.xmp": Self.arw])
        await q.idle()
        #expect(await q.statuses[W.location()] == before, "still waiting for the user")
        #expect(fs.counts.writeSteps == steps, "kept, not retried (and blocked again)")
        if leftover {
            guard case .leftover = before else { Issue.record("expected a leftover"); return }
        } else {
            guard case .changedElsewhere = before else { Issue.record("expected a conflict"); return }
        }
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
    }

    /// A failure other than the folder being gone (an I/O error as the card
    /// went), the frame reshot, Retry all: nothing written.
    @Test func anIOErrorThenAReshootIsNotWritten() async throws {
        let fs = W.card()
        fs.failNext(.create, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: try journalURL()), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        guard case .failed(.io, _)? = await q.statuses[W.location()] else { Issue.record("expected an I/O failure"); return }
        reshoot(fs)
        await q.retryWaiting()
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected another photo"); return }
        #expect(creates(fs) == 1, "only the first, failed attempt")
    }

    /// A tap from a screen whose index is older than a reshoot (never queued
    /// before): nothing written.
    @Test func aTapFromAStaleIndexOntoAReshotFrameIsNotWritten() async throws {
        let fs = W.card()
        reshoot(fs, sameSize: true)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: try journalURL()), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .file(Self.arw))
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected another photo"); return }
        #expect(creates(fs) == 0)
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
    }

    /// A photo whose image file's size couldn't be read is never written
    /// (fails closed); opening the folder again with the file readable and
    /// the same photo there writes it.
    @Test func aPhotoWhoseFileCouldntBeReadWaitsForAReopen() async throws {
        let url = try journalURL()
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo, mainFile: .unknown)
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected held"); return }
        #expect(fs.counts.writeSteps.isEmpty, "not even looked at")
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)],
                                         mainFiles: ["DSC00001.xmp": Self.arw])
        await q.idle()
        #expect(left == SidecarWriteQueue.ReplayLeftovers())
        #expect(await q.statuses.isEmpty)
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// Taken on from the journal at a reopen: checked against the file as
    /// just indexed.
    @Test func aChangeTakenOnFromTheJournalIsChecked() async throws {
        let url = try journalURL()
        let fs = W.card()
        try await leaveUnwritten(url, fs)
        reshoot(fs, sameSize: true)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        // The index read the photo before the reshoot.
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (Self.photo, Self.green4)],
                              mainFiles: ["DSC00001.xmp": Self.arw])
        await q.idle()
        guard case .failed(.notTheSamePhoto, _)? = await q.statuses[W.location()] else { Issue.record("expected another photo"); return }
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
    }

    /// A photo whose name is gone when the folder is opened again: its
    /// change is left for the user.
    @Test func aPhotoGoneAfterAReopenLeavesItsChangeForTheUser() async throws {
        let url = try journalURL()
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        let left = await q.replayJournal(in: W.folder, on: W.volume, current: [:])
        #expect(left.differentPhoto.map(\.location) == [W.location()])
        #expect(await q.statuses.isEmpty)
    }

    /// Without a journal to keep it, a change is never let go on a reopen.
    @Test func withoutAJournalNothingIsLetGo() async throws {
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: Self.photo)
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (PhotoCheck(captureTime: nil, imageSize: 999), Self.green4)])
        #expect(await q.unconfirmed[W.location()] == W.five, "kept")
    }

    /// In one session: a change for another photo under a name whose
    /// earlier change isn't written yet (a reshot frame after the card was
    /// formatted) is refused, not merged into the earlier photo's change.
    /// The same photo, even one that couldn't be identified, merges; one
    /// identified now that wasn't before isn't the same for certain.
    @Test func aChangeForAnotherPhotoInTheSameSessionIsRefused() async throws {
        let t = CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: 1)
        for (first, second, merges) in [
            (Self.photo, PhotoCheck(captureTime: nil, imageSize: 999), false),
            (Self.unidentified, PhotoCheck(captureTime: nil, imageSize: 999), false),
            (Self.unidentified, Self.unidentified, true),
            (PhotoCheck(captureTime: t, imageSize: -1), PhotoCheck(captureTime: t, imageSize: 100), false),
        ] {
            let url = try journalURL()
            let fs = W.card()
            fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: first)
            await q.idle()
            if merges {
                try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: second)
                #expect(await q.unconfirmed[W.location()] == SidecarIntent(rating: .some("5"), label: .some("Red")))
            } else {
                await #expect(throws: PendingScoresJournal.Failure.self) {
                    try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: second)
                }
                #expect(await q.unconfirmed[W.location()] == W.five, "the earlier photo's change, alone")
                #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five)
            }
        }
    }

    /// A change made while the photo couldn't be identified is never
    /// matched to the photo under that name later, even one that can't be
    /// identified either: it may be another photo on a reused card.
    @Test func aChangeMadeWhileThePhotoCouldntBeIdentifiedIsNeverMatchedLater() async throws {
        for now in [Self.photo, Self.unidentified] {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: Self.unidentified)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            let kept = await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (now, Self.green4)])
            await q.idle()
            #expect(kept.unidentified.map(\.location) == [W.location()])
            #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
            #expect(try PendingScoresJournal(url: url).records[W.location()]?.intent == W.five)
        }
    }

    /// A tap on the photo under a name whose earlier change wasn't taken
    /// on (another photo's, or one that can't be matched) is refused: the
    /// earlier change stays until the user discards it.
    @Test func aTapNeverDropsAnEarlierChangeTheQueueDidntTakeOn() async throws {
        let cases: [(made: PhotoCheck, now: PhotoCheck)] = [
            (Self.photo, PhotoCheck(captureTime: nil, imageSize: 999)),
            (Self.photo, Self.unidentified),
            (Self.unidentified, Self.unidentified),
        ]
        for (made, now) in cases {
            let url = try journalURL()
            let fs = W.card()
            try await leaveUnwritten(url, fs, photo: made)
            let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
            await q.replayJournal(in: W.folder, on: W.volume, current: ["DSC00001.xmp": (now, Self.green4)])
            await #expect(throws: PendingScoresJournal.Failure.self) {
                try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4, photo: now)
            }
            await q.idle()
            #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
            let r = try #require(try PendingScoresJournal(url: url).records[W.location()])
            #expect(r.photo == made && r.intent == W.five, "the earlier change is kept as it was")
        }
    }

    @Test func discardingAChangeKeepsWhatTheQueueKnowsIsOnDisk() async throws {
        let fs = W.card()
        fs.failNext(.write, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.resolve(W.location(), .discardChange))
        #expect(await q.unconfirmed.isEmpty)
        #expect(await q.snapshot(in: W.folder, on: W.volume).isEmpty)
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: .empty)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "4", label: "Blue"), "baseline kept: no false conflict")
    }

    /// A write that failed after its rename may be on disk after all. Its
    /// Discard shows what the sidecar holds, and the next change is
    /// written over it, not reported as changed elsewhere.
    @Test func discardingAChangeThatMayHaveLandedShowsWhatIsOnDisk() async throws {
        let fs = W.card()
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        let shown = Mutex<SidecarFields?>(nil)
        let watcher = Task {
            for await e in q.events where e.location == W.location() {
                shown.withLock { $0 = e.pending.applied(to: e.baseline) }
            }
        }
        defer { watcher.cancel() }
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        guard case .failed(.notConfirmed, _)? = await q.statuses[W.location()] else { Issue.record("expected not confirmed"); return }
        let landed = SidecarFields(rating: "5", label: "Green")
        #expect(try W.fields(fs) == landed, "it landed after all")

        #expect(await q.resolve(W.location(), .discardChange))
        await q.idle()
        for _ in 0 ..< 200 where shown.withLock({ $0 }) != landed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shown.withLock { $0 } == landed, "shows what's on disk")

        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: landed)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no false conflict")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Blue"))
    }

    /// With the card out, Discard can't check what the sidecar holds: the
    /// photo waits, shown as failed (not settled over the old value), and
    /// Retry checks it once the card is back. A change over what landed is
    /// then written, not a conflict. Reopening the folder keeps it waiting.
    @Test(arguments: [false, true])
    func discardingWithTheCardOutWaitsToCheckTheSidecar(reopened: Bool) async throws {
        let fs = W.card()
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        let shown = Mutex<SidecarFields?>(nil)
        let watcher = Task {
            for await e in q.events where e.location == W.location() {
                shown.withLock { $0 = e.pending.applied(to: e.baseline) }
            }
        }
        defer { watcher.cancel() }
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        #expect(await q.resolve(W.location(), .discardChange))
        await q.idle()
        guard case .failed(.wrongVolume, _)? = await q.statuses[W.location()] else {
            Issue.record("expected to wait for the card"); return
        }
        #expect(await q.unconfirmed.isEmpty, "the change itself is discarded")
        fs.setVolume(W.volume, for: W.folder.path)
        if reopened {
            await q.forgetSettled(in: W.folder, on: W.volume)
            guard case .failed? = await q.statuses[W.location()] else { Issue.record("still waiting after a reopen"); return }
        }
        await q.retryWaiting()
        await q.idle()
        #expect(await q.statuses.isEmpty, "checked: settled")
        let landed = SidecarFields(rating: "5", label: "Green")
        for _ in 0 ..< 200 where shown.withLock({ $0 }) != landed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shown.withLock { $0 } == landed, "shows what's on disk")
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: landed)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no false conflict")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Blue"))
    }

    /// The card never comes back: the user can stop waiting to check the
    /// sidecar. The queue forgets the photo (its change is already out of
    /// the journal); a later change is checked against the disk as usual.
    @Test func anUncheckedDiscardCanBeForgotten() async throws {
        let fs = W.card()
        fs.failNext(.sync, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        #expect(await q.resolve(W.location(), .discardChange))
        await q.idle()
        guard case .failed? = await q.statuses[W.location()] else { Issue.record("expected to wait for the card"); return }
        let log = SidecarWriteQueueTests.StatusLog(q, W.location())
        fs.setVolume(W.volume, for: W.folder.path)
        let steps = fs.counts.writeSteps.count
        let status = try #require(await q.statuses[W.location()])
        #expect(SidecarWriteQueue.canForget(status, pending: SidecarIntent()), "offered")
        #expect(await q.resolve(W.location(), .forget))
        await log.wait(for: ["written"])
        #expect(log.kinds.last == "written", "the app hears it's settled")
        #expect(await q.statuses.isEmpty)
        await q.retryWaiting()
        await q.idle()
        #expect(fs.counts.writeSteps.count == steps, "not read again")
        // The folder's fresh read shows what landed.
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: SidecarFields(rating: "5", label: "Green"))
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Blue"))
    }

    /// Forget is only for a photo with nothing pending, and where a screen
    /// offers it (`canForget`) it works.
    @Test func forgetKeepsAWaitingChange() async throws {
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        let status = try #require(await q.statuses[W.location()])
        #expect(!SidecarWriteQueue.canForget(status, pending: W.five), "not offered")
        #expect(await !q.resolve(W.location(), .forget))
        #expect(await q.unconfirmed[W.location()] == W.five)
    }

    enum Landing { case landed, notLanded, changedElsewhere }

    /// A newer change made after Discard, while the worker is about to read
    /// the sidecar: written over our own write if it landed, over the old
    /// value if not; a third value is a conflict, nothing written.
    @Test(arguments: [Landing.landed, .notLanded, .changedElsewhere])
    func aChangeDuringDiscardsReadIsWrittenOverWhatsThere(_ landing: Landing) async throws {
        let fs = W.card()
        if landing == .notLanded { fs.failNext(.rename, code: EIO) } else { fs.failNext(.sync, code: EIO) }
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        guard case .failed? = await q.statuses[W.location()] else { Issue.record("expected a failure"); return }
        let other = Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8)
        if landing == .changedElsewhere { fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: other) }
        let gate = fs.hold(.read)
        #expect(await q.resolve(W.location(), .discardChange))
        await gate.reached()
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: Self.green4)
        gate.release()
        await q.idle()
        switch landing {
        case .landed:
            #expect(await q.statuses.isEmpty)
            #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Blue"))
        case .notLanded:
            #expect(await q.statuses.isEmpty)
            #expect(try W.fields(fs) == SidecarFields(rating: "4", label: "Blue"))
        case .changedElsewhere:
            #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: SidecarFields(rating: "1", label: "Green"),
                                                                        intended: SidecarFields(rating: "4", label: "Blue")))
            #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == other, "nothing written")
        }
    }
}

struct AnnounceTests {
    typealias W = SidecarWriterTests

    /// A screen reopening on a folder hears every photo the queue knows,
    /// settled ones included, in order on the event stream.
    @Test func announceReplaysKnownPhotosOnTheStream() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        fs.failNext(.write, name: ".DSC00002.xmp.photox-next", code: EROFS)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), retryDelays: [])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "4", label: "Green"))
        try await q.enqueue(W.five, at: W.location("DSC00002.xmp"), shownOnDisk: SidecarFields(rating: "4", label: "Green"))
        await q.idle()
        var stream = q.events.makeAsyncIterator()
        // Skip what was already emitted.
        var seen = 0
        while seen < 4, await stream.next() != nil { seen += 1 }
        await q.announce(in: W.folder, on: W.volume)
        var announced: [String: SidecarWriteQueue.Status] = [:]
        for _ in 0 ..< 2 {
            if let e = await stream.next() { announced[e.location.sidecarName] = e.status }
        }
        #expect(announced["DSC00001.xmp"] == .written(SidecarFields(rating: "5", label: "Green")), "settled photo announced")
        guard case .failed? = announced["DSC00002.xmp"] else { Issue.record("expected the failure"); return }
    }
}
