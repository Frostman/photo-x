import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXSidecar

/// A share opened through the Files app comes back under a new mount path
/// when it reconnects (`…/smbclientd/<mount ID>/…`, seen on device). Its
/// sidecars are the same ones: their unsaved changes are written at the
/// path the folder was opened at last, never kept twice.
struct ReconnectedShareTests {
    typealias J = JournalReplayTests
    static let base = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd"
    static let before = URL(fileURLWithPath: "\(base)/A1B2C3/photos/2026/shoot")
    static let after = URL(fileURLWithPath: "\(base)/D4E5F6/photos/2026/shoot")
    static let share = VolumeIdentity(kind: .shareSource, value: "smb://editor@nas.local/photos")
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let five = SidecarIntent.rating(of: Score(rating: Rating(5)!))
    static let two = SidecarIntent.rating(of: Score(rating: Rating(2)!))

    static func location(_ folder: URL) -> SidecarLocation {
        SidecarLocation(folder: folder, volume: share, sidecarName: "DSC00001.xmp")
    }

    /// The share as mounted now (at `after`), with one photo and its sidecar.
    static func mounted(_ sidecar: String = SidecarCorpus.mac) -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        fs.add(after.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 100))
        fs.add(after.appending(path: "DSC00001.xmp").path, data: Data(sidecar.utf8))
        fs.setVolume(share, for: after.path)
        return fs
    }

    static func rating(_ fs: MemoryFileSystem) throws -> String? {
        try fs.contents(after.appending(path: "DSC00001.xmp").path).map { try SidecarEditor.read($0) }?.rating
    }

    private func journalURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "pending.log")
    }

    @Test func aShareFolderIsTheSameUnderAnyMountID() {
        #expect(SidecarLocation.sameFolder(Self.before, Self.after))
        #expect(Self.location(Self.before) == Self.location(Self.after))
        #expect(Self.location(Self.before).hashValue == Self.location(Self.after).hashValue)
        #expect(SidecarLocation.sameFolder(Self.before, URL(fileURLWithPath: "\(Self.base)/D4E5F6/photos/2026/shoot/")))
        #expect(!SidecarLocation.sameFolder(Self.before, URL(fileURLWithPath: "\(Self.base)/D4E5F6/photos/2026/other")))
        #expect(!SidecarLocation.sameFolder(Self.before, URL(fileURLWithPath: "\(Self.base)/D4E5F6/other/2026/shoot")))
        #expect(!SidecarLocation.sameFolder(Self.before, URL(fileURLWithPath: "\(Self.base)/D4E5F6")))
        // Another share (its own volume identity) is never the same sidecar.
        let elsewhere = VolumeIdentity(kind: .shareSource, value: "smb://editor@nas.local/archive")
        #expect(Self.location(Self.before) != SidecarLocation(folder: Self.after, volume: elsewhere, sidecarName: "DSC00001.xmp"))
        // Anything else must be the very same folder.
        let lifs = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.lifs"
        let card = URL(fileURLWithPath: "\(lifs)/A1/DCIM/100MSDCF")
        #expect(SidecarLocation.sameFolder(card, card))
        #expect(!SidecarLocation.sameFolder(card, URL(fileURLWithPath: "\(lifs)/B2/DCIM/100MSDCF")))
    }

    /// A journal from a build that kept the old and new paths apart: the
    /// unwritten change at the old path survives a later record (written
    /// and removed) at the new one; two live ones are folded, field by field.
    @Test func aJournalWithTheSameSidecarUnderTwoPathsKeepsEveryChange() throws {
        let dir = try journalURL().deletingLastPathComponent()
        func lines(_ make: (PendingScoresJournal) throws -> Void) throws -> Data {
            let url = dir.appending(path: "\(UUID().uuidString).log")
            try make(try PendingScoresJournal(url: url))
            return try Data(contentsOf: url)
        }
        let atA = try lines { try $0.record(Self.five, at: Self.location(Self.before), photo: J.photo, baseline: Self.green4,
                                             now: Date(timeIntervalSince1970: 1_000)) }
        let red = SidecarIntent.label(.red)
        let atB = try lines { try $0.record(red, at: Self.location(Self.after), photo: J.photo, baseline: Self.green4,
                                             now: Date(timeIntervalSince1970: 2_000)) }
        // B written and removed (by an older build, which matched it exactly).
        let removedB = try lines { j in
            try j.record(red, at: Self.location(Self.after), photo: J.photo, baseline: Self.green4)
            try j.remove(Self.location(Self.after))
        }.split(separator: UInt8(ascii: "\n")).last.map { Data($0) + Data("\n".utf8) } ?? Data()

        let removed = dir.appending(path: "removed.log")
        try (atA + atB + removedB).write(to: removed)
        let one = try PendingScoresJournal(url: removed)
        #expect(one.records.count == 1)
        #expect(one.records.values.first?.intent == Self.five, "A's 5★ kept: \(one.records)")

        let both = dir.appending(path: "both.log")
        try (atA + atB).write(to: both)
        let folded = try PendingScoresJournal(url: both)
        #expect(folded.records.count == 1)
        let record = try #require(folded.records.values.first)
        #expect(record.intent == Self.five.merged(with: red), "both fields: \(record.intent)")
        #expect(record.baseline == Self.green4)
        // Removed once written: gone for good, no twin line left to come back.
        try folded.remove(Self.location(Self.after))
        #expect(try PendingScoresJournal(url: both).records.isEmpty)
    }

    /// Unwritten when the share dropped; after a relaunch the folder opens
    /// at its new path and the change is written there.
    @Test func aChangeLeftAtTheOldPathIsWrittenAtTheNewOneAfterARelaunch() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        let first = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await first.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await first.idle()
        #expect(try Self.rating(fs) == "4", "the old path is gone: nothing written")

        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let left = await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        #expect(left == SidecarWriteQueue.ReplayLeftovers())
        await q.idle()
        #expect(try Self.rating(fs) == "5")
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// In the same session: the failed change is written at the new path
    /// once the folder is opened there, and screens hear about it there.
    @Test func aFailedChangeIsWrittenWhereTheFolderWasOpenedAgain() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        let host = RecordingHost()
        let q = SidecarWriteQueue(fs: fs, host: host, journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await q.idle()
        let failed = await q.statuses[Self.location(Self.after)]
        guard case .failed? = failed else { Issue.record("expected the old path to fail: \(String(describing: failed))"); return }
        await q.forgetSettled(in: Self.after, on: Self.share)
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        let events = await q.snapshot(in: Self.after, on: Self.share)
        #expect(events.allSatisfy { $0.location.folder == Self.after }, "named at the new path: \(events)")
        await q.idle()
        #expect(try Self.rating(fs) == "5")
        #expect(await q.statuses.isEmpty)
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A tap at the new path before the replay joins the earlier change
    /// (one record, never two), and the newer value wins.
    @Test func aTapAtTheNewPathJoinsTheChangeFromTheOldOne() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        let first = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await first.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await first.idle()

        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        await q.forgetSettled(in: Self.after, on: Self.share)
        try await q.enqueue(Self.two, at: Self.location(Self.after), shownOnDisk: Self.green4, photo: J.photo)
        #expect(try PendingScoresJournal(url: url).records.count == 1, "one record for the sidecar")
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        await q.idle()
        #expect(try Self.rating(fs) == "2")
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A photo saved before the share dropped, its sidecar changed by
    /// another app meanwhile: the fresh read wins, not the old baseline.
    @Test func aSettledPhotoAtTheOldPathIsForgottenOnReopen() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        fs.setVolume(Self.share, for: Self.before.path)
        fs.add(Self.before.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 100))
        fs.add(Self.before.appending(path: "DSC00001.xmp").path, data: Data(SidecarCorpus.mac.utf8))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await q.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await q.idle()
        // Reopened at the new path, where another app set 1★ meanwhile.
        let one = SidecarFields(rating: "1", label: "Green")
        fs.add(Self.after.appending(path: "DSC00001.xmp").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8))
        await q.forgetSettled(in: Self.after, on: Self.share)
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, one)])
        try await q.enqueue(Self.two, at: Self.location(Self.after), shownOnDisk: one, photo: J.photo)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no conflict from the old baseline")
        #expect(try Self.rating(fs) == "2")
    }

    /// A write running at the old path when the share drops and the folder
    /// is opened again at the new one: it fails there, and is tried at the
    /// new path at once (never kept twice, nothing written at the old one).
    @Test func aWriteRunningWhenTheShareMovesIsTriedAtTheNewPath() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        fs.setVolume(Self.share, for: Self.before.path)
        fs.add(Self.before.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 100))
        fs.add(Self.before.appending(path: "DSC00001.xmp").path, data: Data(SidecarCorpus.mac.utf8))
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        let gate = fs.hold(.create)
        try await q.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await gate.reached()
        // The old mount is gone; the folder opens at the new path meanwhile.
        fs.fail(Self.before.path, with: FileSystemError(.create, name: "", code: ENOTCONN))
        await q.forgetSettled(in: Self.after, on: Self.share)
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        gate.release()
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try Self.rating(fs) == "5")
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A record set again at the folder's new path stays under the path it
    /// was journaled at, so the old line can't come back after a relaunch
    /// (and be folded back into what was set).
    @Test func aRecordSetAtTheNewPathReplacesTheOneAtTheOldPath() throws {
        let url = try journalURL()
        let red = SidecarIntent.label(.red)
        let j = try PendingScoresJournal(url: url)
        try j.record(Self.five.merged(with: red), at: Self.location(Self.before), photo: J.photo, baseline: Self.green4)
        try j.set(red, at: Self.location(Self.after), photo: J.photo, baseline: Self.green4)
        let reopened = try PendingScoresJournal(url: url)
        #expect(reopened.records.count == 1)
        #expect(reopened.records.values.first?.intent == red, "only what was set: \(reopened.records)")
        #expect(reopened.records.values.first?.location.folder == Self.before)

        try reopened.remove(Self.location(Self.after))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// An Apply of a leftover that fails at the new path takes back only
    /// what the Apply added, and after a relaunch that's still so: the
    /// leftover's 3★ is never written once the user chose again.
    @Test func aFailedApplyAtTheNewPathIsUndoneForGood() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        let temp = Self.after.appending(path: ".DSC00001.xmp.photox-next").path
        fs.add(temp, data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let red = SidecarIntent.label(.red)
        let first = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        try await first.enqueue(red, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await first.idle()

        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        await q.forgetSettled(in: Self.after, on: Self.share)
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        await q.idle()
        guard case .leftover? = await q.statuses[Self.location(Self.after)] else {
            Issue.record("expected the leftover: \(String(describing: await q.statuses))"); return
        }
        fs.failNext(.remove, name: ".DSC00001.xmp.photox-next", code: EIO)
        #expect(await q.resolve(Self.location(Self.after), .applyLeftover))
        await q.idle()
        guard case .failed? = await q.statuses[Self.location(Self.after)] else {
            Issue.record("expected the Apply to fail: \(String(describing: await q.statuses))"); return
        }
        #expect(fs.contents(temp) != nil)

        let reopened = try PendingScoresJournal(url: url)
        #expect(reopened.records.count == 1)
        #expect(reopened.records.values.first?.intent == red, "the leftover's 3★ taken back: \(reopened.records)")
        #expect(reopened.records.values.first?.location.folder == Self.before)

        // After a relaunch the user discards the leftover: only Red is written.
        let again = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: reopened, retryDelays: [])
        await again.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        await again.idle()
        #expect(await again.resolve(Self.location(Self.after), .discardLeftover))
        await again.idle()
        #expect(fs.contents(temp) == nil)
        let fields = try fs.contents(Self.after.appending(path: "DSC00001.xmp").path).map { try SidecarEditor.read($0) }
        #expect(fields == SidecarFields(rating: "4", label: "Red"))
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    /// A window still on the old path: its tap is written where the folder
    /// was opened last.
    @Test func aTapFromTheOldPathIsWrittenAtTheNewOne() async throws {
        let url = try journalURL()
        let fs = Self.mounted()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try PendingScoresJournal(url: url), retryDelays: [])
        await q.forgetSettled(in: Self.after, on: Self.share)
        await q.replayJournal(in: Self.after, on: Self.share, current: ["DSC00001.xmp": (J.photo, Self.green4)])
        try await q.enqueue(Self.five, at: Self.location(Self.before), shownOnDisk: Self.green4, photo: J.photo)
        await q.idle()
        #expect(try Self.rating(fs) == "5")
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }
}
