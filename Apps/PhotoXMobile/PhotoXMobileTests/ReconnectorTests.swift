import Foundation
import Synchronization
import Testing
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
@testable import PhotoXMobile

/// Reconnecting by itself (owner, 2026-12-26): storage that stops
/// answering is looked at again on a schedule, never two looks at once,
/// and its scores are tried again once it answers.
@MainActor
struct ReconnectorTests {
    static let volume = VolumeIdentity(kind: .volumeUUID, value: "CARD-A")
    static let key = StorageKey.volume(volume)
    static let location = SidecarLocation(folder: URL(fileURLWithPath: "/card/DCIM/100MSDCF"), volume: volume,
                                          sidecarName: "DSC00001.xmp")
    static let fields = SidecarFields(rating: "4", label: nil)
    static let pulled = SidecarWriteQueue.Status.failed(.wrongVolume, intended: fields)

    /// What each look finds, in turn (then "missing"), and how many began.
    final class Looks: Sendable {
        private let script = Mutex<[ProbeResult]>([])
        private let began = Mutex(0)
        var count: Int { began.withLock { $0 } }
        func then(_ results: ProbeResult...) { script.withLock { $0 += results } }
        func next() -> ProbeResult {
            began.withLock { $0 += 1 }
            return script.withLock { $0.isEmpty ? .missing : $0.removeFirst() }
        }
    }

    final class Clock: Sendable {
        private let instant = Mutex(ContinuousClock.now)
        var now: ContinuousClock.Instant { instant.withLock { $0 } }
        func advance(_ by: Duration) { instant.withLock { $0 += by } }
    }

    static func at(_ i: Int) -> SidecarLocation {
        SidecarLocation(folder: location.folder, volume: volume, sidecarName: "DSC0000\(i).xmp")
    }

    /// Notes `status` for photo `i`, with `others` as the rest of the
    /// storage's unsettled statuses.
    static func note(_ r: Reconnector, _ status: SidecarWriteQueue.Status, photo i: Int = 1,
                     others: [Int: SidecarWriteQueue.Status] = [:]) {
        var all = Dictionary(uniqueKeysWithValues: others.map { (at($0.key), $0.value) })
        if case .written = status {} else { all[at(i)] = status }
        r.noted(status, at: at(i), on: key, unsettled: all)
    }

    /// Waits up to 3 s for `condition`.
    static func until(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func looksAtOnceThenOnItsScheduleAndRetriesOnceBack() async {
        let looks = Looks()
        var retried: [StorageKey] = []
        let r = Reconnector(delays: [.milliseconds(30), .milliseconds(30)], every: .milliseconds(60),
                            probe: { _, _ in looks.next() }, retry: { retried.append($0) })
        Self.note(r, Self.pulled)
        #expect(r.reconnecting(Self.key))
        await Self.until { looks.count >= 4 }
        #expect(looks.count >= 4, "kept looking: \(looks.count)")
        #expect(retried.isEmpty, "nothing tried while it's missing")
        looks.then(.back)
        await Self.until { !retried.isEmpty }
        #expect(retried.first == Self.key)
        #expect(r.reconnecting(Self.key), "still reconnecting until its scores are saved")
    }

    @Test func theScheduleIsTwoFourEightFifteenThenEveryThirty() {
        let r = Reconnector(probe: { _, _ in .missing }, retry: { _ in })
        #expect((1 ... 7).map { r.wait(after: $0) } == [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30), .seconds(30), .seconds(30)])
    }

    /// A look that hangs (a share that doesn't answer) is never joined by
    /// another, scheduled or asked for.
    @Test func noLookStartsBehindOneThatHangs() async {
        let (answers, answer) = AsyncStream<ProbeResult>.makeStream()
        let began = Mutex(0)
        var retried = 0
        let r = Reconnector(delays: [.milliseconds(10)], every: .milliseconds(10), probe: { _, _ in
            began.withLock { $0 += 1 }
            for await found in answers { return found }
            return .missing
        }, retry: { _ in retried += 1 })
        Self.note(r, Self.pulled)
        await Self.until { began.withLock { $0 } == 1 }
        r.tryAll()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(began.withLock { $0 } == 1)
        answer.yield(.back)
        await Self.until { retried == 1 }
        #expect(retried == 1)
        await Self.until { began.withLock { $0 } == 2 }
        #expect(began.withLock { $0 } == 2, "looks again once the hung one returned")
        answer.finish()
    }

    /// Looks that wait until each is answered by hand.
    final class Gates: Sendable {
        private let slots = Mutex<[CheckedContinuation<ProbeResult, Never>?]>([])
        var count: Int { slots.withLock { $0.count } }
        func look() async -> ProbeResult {
            await withCheckedContinuation { c in slots.withLock { $0.append(c) } }
        }
        func answer(_ i: Int, _ found: ProbeResult) {
            let c = slots.withLock { s in defer { s[i] = nil }; return s[i] }
            c?.resume(returning: found)
        }
    }

    /// An earlier outage's look, returning late, neither speaks for the new
    /// outage nor lets a second look join the one running.
    @Test func aLateLookFromAnEarlierOutageIsIgnored() async {
        let gates = Gates()
        var retried = 0
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), probe: { _, _ in await gates.look() },
                            retry: { _ in retried += 1 })
        Self.note(r, Self.pulled)
        await Self.until { gates.count == 1 }
        Self.note(r, .written(Self.fields))
        #expect(r.outages.isEmpty)
        Self.note(r, Self.pulled)
        await Self.until { gates.count == 2 }
        gates.answer(0, .back)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(retried == 0, "the earlier outage's look")
        #expect(r.outages[Self.key]?.probing == true, "this outage's look still runs")
        #expect(gates.count == 2)
        gates.answer(1, .back)
        await Self.until { retried == 1 }
        #expect(retried == 1)
    }

    /// The clock starts at the first trouble and keeps running through
    /// failed tries (each one pending, then failing again); it stops only
    /// once nothing on the storage is left to save by itself.
    @Test func theOutageLastsUntilEverythingIsSaved() {
        let clock = Clock()
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), now: { clock.now },
                            probe: { _, _ in .missing }, retry: { _ in })
        let start = clock.now
        Self.note(r, Self.pulled, others: [2: .pending(intended: Self.fields)])
        clock.advance(.seconds(40))
        Self.note(r, .pending(intended: Self.fields), others: [2: .pending(intended: Self.fields)])
        Self.note(r, Self.pulled, others: [2: .slow(intended: Self.fields, running: false)])
        #expect(r.outages[Self.key]?.since == start)
        Self.note(r, .written(Self.fields), others: [2: .pending(intended: Self.fields)])
        #expect(r.outages[Self.key]?.since == start, "one still to save")
        // A conflict waits for the user, not for the card.
        Self.note(r, .written(Self.fields), photo: 2, others: [3: .changedElsewhere(onDisk: Self.fields, intended: Self.fields)])
        #expect(r.outages[Self.key] == nil)
        Self.note(r, Self.pulled)
        #expect(r.outages[Self.key]?.since == clock.now, "a new outage, a new clock")
    }

    @Test func aFailureNoReconnectCanFixStartsNothing() {
        let r = Reconnector(probe: { _, _ in .missing }, retry: { _ in })
        let locked = SidecarWriteQueue.Status.failed(.io(FileSystemError(.create, name: "DSC00001.xmp", code: EROFS)), intended: Self.fields)
        for status in [locked, .failed(.notTheSamePhoto, intended: Self.fields), .failed(.readBackMismatch, intended: Self.fields),
                       .pending(intended: Self.fields)] {
            Self.note(r, status)
        }
        #expect(r.outages.isEmpty)
        #expect(!r.reconnecting(Self.key))
    }

    /// It answers, but only the user can settle what's there (another card
    /// or server, a refused sign-in, the folder gone): not reconnecting, its
    /// scores tried once so they fail with the real reason, not again while
    /// that's what it finds; tried again once it's back.
    @Test func whatNeedsTheUserIsTriedOnceAndNotShownAsReconnecting() async {
        let looks = Looks()
        looks.then(.needsUser, .needsUser, .needsUser)
        var retried = 0
        let r = Reconnector(delays: [.milliseconds(20)], every: .milliseconds(20), probe: { _, _ in looks.next() },
                            retry: { _ in retried += 1 })
        Self.note(r, Self.pulled)
        await Self.until { looks.count >= 3 }
        #expect(!r.reconnecting(Self.key))
        #expect(retried == 1)
        looks.then(.back)
        await Self.until { retried == 2 }
        #expect(r.reconnecting(Self.key))
    }

    /// Another server known to answer at the address: red from the start,
    /// never amber first.
    @Test func whatsKnownAtOnceIsNeverShownAsReconnecting() {
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), probe: { _, _ in .missing },
                            known: { _ in .needsUser }, retry: { _ in })
        Self.note(r, Self.pulled)
        #expect(!r.reconnecting(Self.key))
    }

    /// A connection that works (each write reports one) tries the scores
    /// again once until the next look, never on every report.
    @Test func reportsOfAWorkingConnectionRetryOncePerLook() async {
        let looks = Looks()
        var retried = 0
        let r = Reconnector(delays: [.milliseconds(80)], every: .milliseconds(80), probe: { _, _ in looks.next() },
                            retry: { _ in retried += 1 })
        Self.note(r, Self.pulled)
        await Self.until { looks.count == 1 && r.outages[Self.key]?.probing == false }
        for _ in 0 ..< 5 { r.answered(Self.key) }
        #expect(retried == 1)
        await Self.until { looks.count == 2 && r.outages[Self.key]?.probing == false }
        r.answered(Self.key)
        r.answered(Self.key)
        #expect(retried == 2, "once more after the next look")
        r.answered(.volume(VolumeIdentity(kind: .volumeUUID, value: "OTHER")))
        #expect(retried == 2, "nothing for storage that isn't out")
    }

    /// The folder gone, say: a write's own connect working doesn't make it
    /// "reconnecting" again (no amber blip between looks).
    @Test func aWorkingConnectionLeavesWhatNeedsTheUser() {
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), probe: { _, _ in .missing },
                            known: { _ in .needsUser }, retry: { _ in })
        Self.note(r, Self.pulled)
        r.answered(Self.key)
        #expect(!r.reconnecting(Self.key))
    }

    /// Back in the foreground, a network change, Try again: looked at now,
    /// not at the next scheduled look.
    @Test func tryAllLooksNow() async {
        let looks = Looks()
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), probe: { _, _ in looks.next() }, retry: { _ in })
        Self.note(r, Self.pulled)
        await Self.until { looks.count == 1 && r.outages[Self.key]?.probing == false }
        r.tryAll()
        await Self.until { looks.count == 2 }
        #expect(looks.count == 2)
    }

    @Test func forgettingEndsTheOutage() {
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), probe: { _, _ in .missing }, retry: { _ in })
        Self.note(r, Self.pulled)
        r.forget(Self.key)
        #expect(r.outages.isEmpty && !r.reconnecting(Self.key))
    }

    /// A folder whose volume reads as `answer` (or fails with an errno).
    final class Answering: SidecarFileSystem, @unchecked Sendable {
        let base = LocalFileSystem()
        let answer: Result<VolumeIdentity?, FileSystemError>
        init(_ answer: Result<VolumeIdentity?, FileSystemError>) { self.answer = answer }
        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try base.read(file, offset: offset, length: length)
        }
        func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try answer.get() }
        func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
            throw FileSystemError.wrongVolume(folder)
        }
    }

    /// A card's look: the same card is back; another is in the slot; the
    /// folder isn't there (pulled, or somewhere iOS doesn't show PhotoX:
    /// looked for again); there but PhotoX's access lapsed (open it again).
    @Test func aCardsLookTellsBackFromAnotherFromMissing() async {
        func look(_ answer: Result<VolumeIdentity?, FileSystemError>) async -> ProbeResult {
            await LocalProbe.look(Answering(answer), folder: Self.location.folder, volume: Self.volume)
        }
        func failing(_ code: Int32) -> Result<VolumeIdentity?, FileSystemError> {
            .failure(FileSystemError(.volume, name: "100MSDCF", code: code))
        }
        #expect(await look(.success(Self.volume)) == .back)
        #expect(await look(.success(VolumeIdentity(kind: .volumeUUID, value: "CARD-B"))) == .needsUser)
        #expect(await look(.success(nil)) == .needsUser, "a volume that can't be told apart")
        #expect(await look(failing(ENOENT)) == .missing)
        #expect(await look(failing(ENXIO)) == .missing)
        #expect(await look(failing(EPERM)) == .needsUser)
        #expect(await look(failing(EACCES)) == .needsUser)
    }

    /// Its first seconds are quiet (shown as saving); then loud (amber),
    /// with no event needed. A new outage starts quiet again.
    @Test func troubleIsQuietForItsFirstSecondsThenLoud() async {
        let r = Reconnector(delays: [.seconds(60)], every: .seconds(60), quiet: .milliseconds(150),
                            probe: { _, _ in .missing })
        Self.note(r, Self.pulled)
        #expect(r.isQuiet(Self.key))
        await Self.until { !r.isQuiet(Self.key) }
        #expect(!r.isQuiet(Self.key) && r.reconnecting(Self.key))
        Self.note(r, .written(Self.fields))
        Self.note(r, Self.pulled)
        #expect(r.isQuiet(Self.key), "a new outage, quiet again")
        let loudAtOnce = Reconnector(quiet: .zero, probe: { _, _ in .missing })
        Self.note(loudAtOnce, Self.pulled)
        #expect(!loudAtOnce.isQuiet(Self.key))
    }
}
