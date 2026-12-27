import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXSidecar

/// Records the queue's calls to the app.
final class RecordingHost: SidecarQueueHost {
    private let calls = Mutex<[String]>([])
    var log: [String] { calls.withLock { $0 } }
    func beginAccess(to folder: URL) { calls.withLock { $0.append("access+ \(folder.lastPathComponent)") } }
    func endAccess(to folder: URL) { calls.withLock { $0.append("access- \(folder.lastPathComponent)") } }
    func beginBackgroundWork() { calls.withLock { $0.append("bg+") } }
    func endBackgroundWork() { calls.withLock { $0.append("bg-") } }
}

struct SidecarWriteQueueTests {
    typealias W = SidecarWriterTests
    static let green4 = SidecarFields(rating: "4", label: "Green")
    static let five = SidecarFields(rating: "5", label: "Green")

    private func queue(_ fs: MemoryFileSystem, _ host: RecordingHost = RecordingHost(), retries: Int = 2,
                       journal: sending PendingScoresJournal = .inMemory()) -> SidecarWriteQueue {
        SidecarWriteQueue(fs: fs, host: host, journal: journal, retryDelays: Array(repeating: .zero, count: retries))
    }

    @Test func writesAndBalancesAccessAndBackgroundTime() async throws {
        let fs = W.card()
        let host = RecordingHost()
        let q = queue(fs, host)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
        #expect(host.log.filter { $0.hasPrefix("access") } == ["access+ 100MSDCF", "access- 100MSDCF"])
        #expect(host.log.filter { $0.hasPrefix("bg") } == ["bg+", "bg-"])
        #expect(await q.unconfirmed.isEmpty)
        #expect(await q.statuses.isEmpty)
    }

    @Test func rapidChangesMergeAndTheLatestWins() async throws {
        let fs = W.card()
        let q = queue(fs)
        for stars in [1, 2, 3] {
            try await q.enqueue(.rating(of: Score(rating: Rating(stars)!)), at: W.location(), shownOnDisk: Self.green4)
        }
        try await q.enqueue(.label(.purple), at: W.location(), shownOnDisk: Self.green4)
        try await q.enqueue(.rating(of: Score(isRejected: true)), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "-1", label: "Purple"))
    }

    @Test func changesDuringAWriteAreKeptAndShownOnTopOfIt() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        #expect(await q.unconfirmed[W.location()] == SidecarIntent(rating: .some("5"), label: .some("Red")),
                "the in-flight change counts as unconfirmed")
        #expect(await q.statuses[W.location()] == .pending(intended: SidecarFields(rating: "5", label: "Red")),
                "no flicker back to 4★")
        gate.release()
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
        #expect(await q.unconfirmed.isEmpty)
    }

    /// A write the card doesn't answer is reported as a problem once it has
    /// run too long, and keeps running (it may still land): never timed
    /// out or abandoned. Writes behind it wait.
    @Test func aWriteThatHangsIsReportedUntilItReturns() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        let gate = fs.hold(.rename)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [], slowAfter: .milliseconds(50))
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        try await q.enqueue(W.five, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4)
        await gate.reached()
        for _ in 0 ..< 200 where await q.statuses[W.location()] != .slow(intended: Self.five, running: true) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await q.statuses[W.location()] == .slow(intended: Self.five, running: true))
        #expect(await q.statuses[W.location("DSC00002.xmp")] == .pending(intended: Self.five), "waiting behind it")
        #expect(fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count == 1, "the one write, still running")
        gate.release()
        await q.idle()
        #expect(await q.statuses.isEmpty, "settled as written")
        #expect(try W.fields(fs) == Self.five)
        #expect(try W.fields(fs, "DSC00002.xmp") == Self.five)
        #expect(fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count == 2, "not written again")
    }

    /// Collects the statuses the event stream carries for `location`.
    final class StatusLog: Sendable {
        private final class Box: Sendable { let seen = Mutex<[SidecarWriteQueue.Status]>([]) }
        private let box = Box()
        private let task: Task<Void, Never>
        init(_ q: SidecarWriteQueue, _ location: SidecarLocation) {
            let box = self.box
            task = Task { for await e in q.events where e.location == location { box.seen.withLock { $0.append(e.status) } } }
        }
        var statuses: [SidecarWriteQueue.Status] { box.seen.withLock { $0 } }
        /// The distinct kinds in order, repeats folded: "pending", "slow", …
        var kinds: [String] {
            statuses.map { s -> String in
                switch s {
                case .pending: "pending"
                case .written: "written"
                case .failed: "failed"
                case .changedElsewhere: "changedElsewhere"
                case .leftover: "leftover"
                case .slow: "slow"
                }
            }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
        func wait(for kinds: [String]) async {
            for _ in 0 ..< 300 where self.kinds != kinds { try? await Task.sleep(for: .milliseconds(10)) }
        }
        deinit { task.cancel() }
    }

    /// What the app hears: pending, slow, then written.
    @Test func aSlowWriteIsHeardOnTheEventStream() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await log.wait(for: ["pending", "slow"])
        gate.release()
        await q.idle()
        await log.wait(for: ["pending", "slow", "written"])
        #expect(log.kinds == ["pending", "slow", "written"])
    }

    @Test func aQuickWriteIsNeverSlow() async throws {
        let fs = W.card()
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        try await Task.sleep(for: .milliseconds(150))
        await log.wait(for: ["pending", "written"])
        #expect(log.kinds == ["pending", "written"])
    }

    /// A slow write that then fails and is retried stays reported as slow
    /// through the retry delay (not running: nothing waits behind it),
    /// until a write succeeds.
    @Test func aSlowWriteStaysReportedThroughItsRetries() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.rename, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.seconds(1)], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await log.wait(for: ["pending", "slow"])
        gate.release()
        let waiting = SidecarWriteQueue.Status.slow(intended: Self.five, running: false)
        for _ in 0 ..< 80 where await q.statuses[W.location()] != waiting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await q.statuses[W.location()] == waiting, "still reported while it waits to retry")
        await q.idle()
        await log.wait(for: ["pending", "slow", "written"])
        #expect(log.kinds == ["pending", "slow", "written"])
        #expect(try W.fields(fs) == Self.five)
    }

    /// A retry that hangs too is reported as running again: the writes
    /// behind it wait, and the app says so.
    @Test func aHungRetryIsReportedAsRunning() async throws {
        let fs = W.card()
        let first = fs.hold(.rename)
        fs.failNext(.rename, code: EIO)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.milliseconds(100)], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await first.reached()
        let running = SidecarWriteQueue.Status.slow(intended: Self.five, running: true)
        let waiting = SidecarWriteQueue.Status.slow(intended: Self.five, running: false)
        // Generous waits: only the order of what the app hears matters.
        func waitFor(_ done: () -> Bool) async throws {
            for _ in 0 ..< 1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await waitFor { log.statuses.contains(running) }
        let second = fs.hold(.rename)
        first.release()
        await second.reached()
        try await waitFor { log.statuses.contains(waiting) }
        #expect(log.statuses.contains(waiting), "between the attempts")
        func runningAgain() -> Bool {
            let seen = log.statuses
            guard let between = seen.lastIndex(of: waiting) else { return false }
            return seen[between...].contains(running)
        }
        try await waitFor(runningAgain)
        #expect(runningAgain(), "the app hears the second attempt hangs")
        second.release()
        await q.idle()
        #expect(await q.statuses.isEmpty)
    }

    /// After a slow write failed for good, Retry all starts afresh: pending,
    /// and slow again only if the new attempt hangs too.
    @Test func retryingASlowWriteThatFailedStartsAfresh() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.rename, code: EROFS)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await log.wait(for: ["pending", "slow"])
        gate.release()
        await q.idle()
        await log.wait(for: ["pending", "slow", "failed"])
        let again = fs.hold(.rename)
        await q.retryWaiting()
        await again.reached()
        await log.wait(for: ["pending", "slow", "failed", "pending", "slow"])
        again.release()
        await q.idle()
        await log.wait(for: ["pending", "slow", "failed", "pending", "slow", "written"])
        #expect(log.kinds == ["pending", "slow", "failed", "pending", "slow", "written"])
    }

    /// A slow write that fails for good is reported as failed.
    @Test func aSlowWriteThatFailsIsReportedAsFailed() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        fs.failNext(.rename, code: EROFS)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [], slowAfter: .milliseconds(50))
        let log = StatusLog(q, W.location())
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await log.wait(for: ["pending", "slow"])
        gate.release()
        await q.idle()
        await log.wait(for: ["pending", "slow", "failed"])
        #expect(log.kinds == ["pending", "slow", "failed"])
    }

    @Test func retryableFailuresAreRetried() async throws {
        let fs = W.card()
        fs.failNext(.rename, code: EIO)
        fs.failNext(.rename, code: EIO)
        let q = queue(fs, retries: 3)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
        #expect(await q.statuses.isEmpty)
    }

    /// The temp's create reached the NAS but its reply was lost: the retry
    /// removes that empty temp (its own) and writes, instead of stopping on
    /// "an earlier save was interrupted".
    @Test func aCreateWhoseReplyWasLostIsRetriedPastItsEmptyTemp() async throws {
        let fs = W.card()
        fs.failAfter(.create, code: ETIMEDOUT)
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.zero])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "4", label: "Green"))
        await q.idle()
        let statuses = await q.statuses
        #expect(statuses.isEmpty, "\(statuses)")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Green"))
        #expect(W.temp(fs) == nil)
    }

    @Test func aLockedCardFailsAtOnce() async throws {
        let fs = W.card()
        fs.failNext(.create, code: EROFS)
        let q = queue(fs, retries: 4)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses[W.location()] == .failed(.io(FileSystemError(.create, name: ".DSC00001.xmp.photox-next", code: EROFS)),
                                                          intended: Self.five))
        #expect(fs.counts.writeSteps.filter { $0.hasPrefix("create") }.count == 1, "not retried")
    }

    @Test func aRetryingPhotoDoesntHoldUpOthers() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: "DSC00002.xmp").path, data: W.oldSidecar)
        fs.failNext(.write, name: ".DSC00001.xmp.photox-next", code: EIO)
        // A delay well past the wait below, so a busy test machine can't
        // let the first photo's retry land before the check.
        let q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: .inMemory(), retryDelays: [.seconds(3)])
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        try await q.enqueue(W.five, at: W.location("DSC00002.xmp"), shownOnDisk: Self.green4)
        // The second photo lands while the first waits out its delay.
        for _ in 0 ..< 150 where try W.fields(fs, "DSC00002.xmp") != Self.five {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try W.fields(fs, "DSC00002.xmp") == Self.five)
        #expect(try W.fields(fs) == Self.green4, "first still waiting")
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
    }

    @Test func exhaustedRetriesKeepTheChangeUntilRetried() async throws {
        let fs = W.card()
        for _ in 0 ..< 3 { fs.failNext(.write, code: EIO) }
        let q = queue(fs, retries: 2)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        guard case .failed(.io, let intended)? = await q.statuses[W.location()] else {
            Issue.record("expected an I/O failure"); return
        }
        #expect(intended == Self.five)
        #expect(await q.unconfirmed[W.location()] == W.five)
        await q.retryWaiting()
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
        #expect(await q.unconfirmed.isEmpty)
    }

    @Test func aFailedFolderFlushAfterTheRenameIsFlushedAgainNotAConflict() async throws {
        let fs = W.card()
        fs.failNext(.sync, code: EIO)
        let q = queue(fs, retries: 2)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses.isEmpty, "settled as written")
        #expect(fs.counts.writeSteps.filter { $0 == "sync" }.count == 2, "flushed again")
        fs.pull()
        #expect(try W.fields(fs) == Self.five, "durable")
    }

    @Test func aSwappedCardWaitsThenWrites() async throws {
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = queue(fs, retries: 5)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses[W.location()] == .failed(.wrongVolume, intended: Self.five))
        #expect(fs.counts.writeSteps.isEmpty, "nothing touched on the other card")
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        fs.setVolume(W.volume, for: W.folder.path)
        await q.retryWaiting()
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
    }

    /// A card or server found back tries only its own photos again.
    @Test func retryingSomePhotosLeavesTheOthersWaiting() async throws {
        let fs = W.card()
        let other = URL(fileURLWithPath: "/card/DCIM/101MSDCF")
        fs.add(other.appending(path: "DSC00001.ARW").path, data: Data(repeating: 1, count: 100))
        fs.add(other.appending(path: "DSC00001.xmp").path, data: W.oldSidecar)
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: other.path)
        let q = queue(fs, retries: 0)
        let otherLocation = SidecarLocation(folder: other, volume: W.volume, sidecarName: "DSC00001.xmp")
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        try await q.enqueue(W.five, at: otherLocation, shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses.count == 2, "both wait: the card is elsewhere")

        fs.setVolume(W.volume, for: W.folder.path)
        fs.setVolume(W.volume, for: other.path)
        await q.retryWaiting { $0.folder == W.folder }
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
        #expect(await q.statuses.keys.map(\.self) == [otherLocation], "the other folder still waits")
        #expect(await q.statuses[otherLocation] == .failed(.wrongVolume, intended: Self.five))
        #expect(fs.contents(other.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "untouched")

        await q.retryWaiting()
        await q.idle()
        #expect(await q.statuses.isEmpty)
        #expect(try SidecarEditor.read(fs.contents(other.appending(path: "DSC00001.xmp").path)!) == Self.five)
    }

    @Test func aConflictBlocksEveryLaterChangeUntilTheUserDecides() async throws {
        let fs = W.card()
        let q = queue(fs)
        // The app showed 2★; the file says 4★ Green (edited elsewhere).
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "2"))
        await q.idle()
        #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: Self.green4, intended: SidecarFields(rating: "5")))
        // A second press must not resolve it by overwriting.
        try await q.enqueue(.rating(of: Score(rating: Rating(1)!)), at: W.location(), shownOnDisk: SidecarFields(rating: "2"))
        await q.idle()
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
        #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: Self.green4, intended: SidecarFields(rating: "1")))
        // The user writes theirs over the disk's values.
        #expect(await q.resolve(W.location(), .writeMine(onDisk: Self.green4)))
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "1", label: "Green"))
    }

    /// Written this session, then changed in another app, then the folder
    /// opened again: the fresh read is the baseline, not the queue's old
    /// one, so the next change is written, not reported as a conflict.
    @Test func reopeningAFolderTrustsTheFreshRead() async throws {
        let fs = W.card()
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
        // Another app puts 4★ Green back.
        fs.add(W.folder.appending(path: "DSC00001.xmp").path, data: W.oldSidecar)

        await q.forgetSettled(in: W.folder, on: W.location().volume)
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no conflict")
        #expect(try W.fields(fs) == SidecarFields(rating: "4", label: "Red"))
    }

    @Test func forgettingSettledKeepsPhotosWithWork() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await q.forgetSettled(in: W.folder, on: W.location().volume)
        #expect(await q.statuses[W.location()] == .pending(intended: Self.five), "a write under way stays")
        gate.release()
        await q.idle()
        #expect(try W.fields(fs) == Self.five)
    }

    @Test func forgettingSettledKeepsAFailedChange() async throws {
        let fs = W.card()
        fs.failNext(.create, code: EROFS)
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        guard case .failed? = await q.statuses[W.location()] else { Issue.record("expected a failure"); return }
        await q.forgetSettled(in: W.folder, on: W.location().volume)
        guard case .failed? = await q.statuses[W.location()] else { Issue.record("the failed change must stay"); return }
        #expect(await q.unconfirmed[W.location()] != nil)
    }

    /// Forgotten before the folder is read; a write that lands after that
    /// is newer than the read, so its baseline is kept: a later change made
    /// against the (older) read is written, not reported as a conflict.
    @Test func aWriteSettlingAfterTheForgetIsKept() async throws {
        let fs = W.card()
        let gate = fs.hold(.rename)
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await gate.reached()
        await q.forgetSettled(in: W.folder, on: W.location().volume)
        gate.release()
        await q.idle()
        // The folder's read saw 4★ Green (before the write landed).
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await q.statuses.isEmpty, "no conflict")
        #expect(try W.fields(fs) == SidecarFields(rating: "5", label: "Red"))
    }

    @Test func keepingTheDiskForgetsThePendingChange() async throws {
        let fs = W.card()
        let q = queue(fs)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: SidecarFields(rating: "2"))
        await q.idle()
        #expect(await q.resolve(W.location(), .keepDisk(onDisk: Self.green4)))
        #expect(await q.unconfirmed.isEmpty)
        try await q.enqueue(.label(.blue), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(try W.fields(fs) == SidecarFields(rating: "4", label: "Blue"))
    }

    @Test func resolvingAPhotoThatIsntBlockedDoesNothing() async throws {
        let fs = W.card()
        let q = queue(fs)
        #expect(await !q.resolve(W.location(), .keepDisk(onDisk: .empty)))
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        #expect(await !q.resolve(W.location(), .keepDisk(onDisk: .empty)))
        #expect(try W.fields(fs) == Self.five)
    }

    @Test(arguments: [true, false])
    func leftoversAreAppliedOrDiscardedThroughTheQueue(apply: Bool) async throws {
        let fs = W.card()
        let temp = W.folder.appending(path: ".DSC00001.xmp.photox-next").path
        fs.add(temp, data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let q = queue(fs)
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        guard case .leftover(let found, let intended)? = await q.statuses[W.location()] else {
            Issue.record("expected a leftover"); return
        }
        #expect(found.intended == SidecarFields(rating: "3", label: "Green"))
        #expect(intended == SidecarFields(rating: "4", label: "Red"))
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar, "nothing written")
        #expect(await q.resolve(W.location(), apply ? .applyLeftover : .discardLeftover))
        await q.idle()
        #expect(fs.contents(temp) == nil)
        // Apply: the interrupted 3★ under the newer Red label. Discard: just Red.
        #expect(try W.fields(fs) == (apply ? SidecarFields(rating: "3", label: "Red") : SidecarFields(rating: "4", label: "Red")))
    }

    @Test func applyingALeftoverThatConflictsKeepsTheChange() async throws {
        let fs = W.card()
        fs.add(W.folder.appending(path: ".DSC00001.xmp.photox-next").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">3<").utf8))
        let q = queue(fs)
        try await q.enqueue(.label(.red), at: W.location(), shownOnDisk: Self.green4)
        await q.idle()
        // Meanwhile another device changed the sidecar.
        fs.add(W.folder.appending(path: "DSC00001.xmp").path,
               data: Data(SidecarCorpus.mac.replacingOccurrences(of: ">4<", with: ">1<").utf8))
        #expect(await q.resolve(W.location(), .applyLeftover))
        await q.idle()
        #expect(await q.statuses[W.location()] == .changedElsewhere(onDisk: SidecarFields(rating: "1", label: "Green"),
                                                                    intended: SidecarFields(rating: "3", label: "Red")))
        #expect(await q.unconfirmed[W.location()] == SidecarIntent(rating: .some("3"), label: .some("Red")))
    }

    @Test func theJournalHoldsChangesUntilTheyAreOnDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = try PendingScoresJournal(url: dir.appending(path: "pending.log"))
        let fs = W.card()
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: W.folder.path)
        let q = queue(fs, journal: journal)
        let photo = PhotoCheck(captureTime: nil, imageSize: 100)
        try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: photo)
        await q.idle()
        // Not written (wrong card): still in the journal, after a reopen too.
        #expect(try PendingScoresJournal(url: dir.appending(path: "pending.log")).records[W.location()]?.intent == W.five)
        fs.setVolume(W.volume, for: W.folder.path)
        await q.retryWaiting()
        await q.idle()
        #expect(try PendingScoresJournal(url: dir.appending(path: "pending.log")).records.isEmpty)
    }

    @Test func aChangeThatCantBeJournaledIsRefused() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let journal = try PendingScoresJournal(url: dir.appending(path: "pending.log"))
        let fs = W.card()
        let q = queue(fs, journal: journal)
        await #expect(throws: PendingScoresJournal.Failure.self) {
            try await q.enqueue(W.five, at: W.location(), shownOnDisk: Self.green4, photo: PhotoCheck(captureTime: nil, imageSize: 1))
        }
        await q.idle()
        #expect(await q.unconfirmed.isEmpty)
        #expect(fs.contents(W.folder.appending(path: "DSC00001.xmp").path) == W.oldSidecar)
    }

    /// After a verified write, a field stays pending only while the disk
    /// doesn't hold its value: one changed during the write to what's there
    /// anyway (clearing a label the file doesn't have) is settled, as the
    /// journal's confirm settles it.
    @Test func aFieldTheDiskAlreadyHoldsIsSettled() {
        let pending = SidecarIntent(rating: .some("2"), label: .some("Red"))
        #expect(pending.notYet(on: SidecarFields(rating: "5")) == pending)
        #expect(SidecarIntent(rating: .some("5")).notYet(on: SidecarFields(rating: "5")) == SidecarIntent())
        let cleared = SidecarIntent(rating: .some("1"), label: .some(nil))
        #expect(cleared.notYet(on: SidecarFields(rating: "3")) == SidecarIntent(rating: .some("1")))
    }
}
