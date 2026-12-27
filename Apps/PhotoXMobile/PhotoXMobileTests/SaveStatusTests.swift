import Foundation
import Testing
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import Synchronization
@testable import PhotoXMobile

/// The save status: which state each photo's write is in, the shoot's
/// worst, and "Saving" without flicker.
@MainActor
struct SaveStatusTests {
    static let fields = SidecarFields(rating: "4", label: nil)
    static func io(_ code: Int32) -> SidecarWriteError { .io(FileSystemError(.write, name: "DSC00001.xmp", code: code)) }

    @Test func eachWriteStatusHasItsState() {
        typealias S = SidecarWriteQueue.Status
        func of(_ s: S, stalled: Bool = false, reconnecting: Bool = false) -> SaveState {
            SaveState.of(s, stalled: stalled, reconnecting: reconnecting)
        }
        #expect(of(.written(Self.fields)) == .saved)
        #expect(of(.pending(intended: Self.fields)) == .saving)
        #expect(of(.pending(intended: Self.fields), stalled: true) == .waiting, "behind a write that isn't answering")
        #expect(of(.pending(intended: Self.fields), reconnecting: true) == .waiting, "between tries while reconnecting")
        #expect(of(.slow(intended: Self.fields, running: true)) == .waiting)
        #expect(of(.slow(intended: Self.fields, running: false)) == .waiting)
        // Amber only where PhotoX provably tries again by itself: a failure
        // for want of a connection while its storage is being reconnected.
        #expect(of(.failed(Self.io(EHOSTDOWN), intended: Self.fields), reconnecting: true) == .waiting)
        #expect(of(.failed(.notConfirmed(FileSystemError(.rename, name: "DSC00001.xmp", code: EHOSTDOWN)), intended: Self.fields), reconnecting: true) == .waiting)
        #expect(of(.failed(Self.io(EIO), intended: Self.fields), reconnecting: true) == .waiting)
        #expect(of(.failed(.wrongVolume, intended: Self.fields), reconnecting: true) == .waiting, "a pulled card, being looked for")
        #expect(of(.failed(Self.io(EHOSTDOWN), intended: Self.fields)) == .needsYou, "not being reconnected")
        #expect(of(.failed(.wrongVolume, intended: Self.fields)) == .needsYou, "another card found there")
        // Never amber: only the user can settle these.
        #expect(of(.failed(Self.io(ENEEDAUTH), intended: Self.fields), reconnecting: true) == .needsYou, "sign-in")
        #expect(of(.failed(Self.io(EROFS), intended: Self.fields), reconnecting: true) == .needsYou, "a locked card")
        #expect(of(.failed(.readBackMismatch, intended: Self.fields), reconnecting: true) == .needsYou)
        #expect(of(.failed(.notTheSamePhoto, intended: Self.fields), reconnecting: true) == .needsYou)
        #expect(of(.failed(.notTheSamePhoto, intended: Self.fields)) == .needsYou)
        #expect(of(.changedElsewhere(onDisk: Self.fields, intended: Self.fields)) == .needsYou)
    }

    @Test func theWorstStateShowsWithItsCount() {
        func of(_ states: [SaveState], earlier: Int = 0, stopped: Bool = false, shown: Bool = false, saving: Int = 0) -> SaveSummary {
            SaveSummary.of(states: states, earlier: earlier, stopped: stopped, savingShown: shown, saving: saving)
        }
        #expect(of([]) == .saved)
        #expect(of([.saving, .saving]) == .saved, "saving for under a second shows nothing")
        #expect(of([.saving, .saving], shown: true, saving: 2) == SaveSummary(state: .saving, count: 2))
        #expect(of([.saving, .waiting, .waiting], shown: true, saving: 1) == SaveSummary(state: .waiting, count: 2))
        #expect(of([.waiting, .needsYou]) == SaveSummary(state: .needsYou, count: 1))
        #expect(of([.waiting], earlier: 2) == SaveSummary(state: .needsYou, count: 2), "earlier changes need the user")
        #expect(of([], stopped: true) == SaveSummary(state: .needsYou, count: 0), "saving stopped on this device")
    }

    /// On a card each save lands in milliseconds: fast culling never shows
    /// "Saving".
    @Test func aQuickSaveNeverShowsSaving() {
        let t = ContinuousClock.now
        var s = SavingIndicator()
        var r = s.update(oldest: t, now: t)
        #expect(!r.shows && r.next == t + .seconds(1))
        r = s.update(oldest: t, now: t + .milliseconds(900))
        #expect(!r.shows)
        r = s.update(oldest: nil, now: t + .milliseconds(950))
        #expect(!r.shows && r.next == nil)
        // Taps one after another, each saved within the second.
        for i in 1 ... 20 {
            let start = t + .milliseconds(1000 + 300 * i)
            #expect(!s.update(oldest: start, now: start + .milliseconds(200)).shows)
            #expect(!s.update(oldest: nil, now: start + .milliseconds(250)).shows)
        }
    }

    /// A save over a second shows "Saving", which then stays at least a
    /// second, and while anything is still saving.
    @Test func aSlowSaveShowsSavingForAtLeastASecond() {
        let t = ContinuousClock.now
        var s = SavingIndicator()
        #expect(s.update(oldest: t, now: t + .seconds(1)).shows)
        // Landed right after: held to a second in all.
        var r = s.update(oldest: nil, now: t + .milliseconds(1100))
        #expect(r.shows && r.next == t + .seconds(2))
        // A new tap meanwhile, under a second old: still showing, no blink.
        r = s.update(oldest: t + .milliseconds(1500), now: t + .milliseconds(1900))
        #expect(r.shows)
        r = s.update(oldest: t + .milliseconds(1500), now: t + .seconds(5))
        #expect(r.shows, "while anything is saving")
        r = s.update(oldest: nil, now: t + .milliseconds(5100))
        #expect(!r.shows && r.next == nil, "shown long enough")
        // Starts afresh: the next save shows only after its own second.
        #expect(!s.update(oldest: t + .seconds(6), now: t + .milliseconds(6500)).shows)
    }

    @Test func photosSavingOverASecondAreMarked() {
        let t = ContinuousClock.now
        let r = SavingIndicator.photos(since: ["a": t, "b": t + .milliseconds(400), "c": t + .milliseconds(700)],
                                       now: t + .milliseconds(1500))
        #expect(r.ids == ["a", "b"])
        #expect(r.next == t + .milliseconds(1700))
    }

    func waitUntil(seconds: Int = 10, _ condition: () -> Bool) async {
        for _ in 0 ..< seconds * 40 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("timed out")
    }

    /// A real window: a write the card holds is saving, shown only once
    /// it's taken a second, and the status holds a second before clearing.
    @Test func aHeldWriteShowsSavingAfterASecond() async throws {
        let id = UUID().uuidString
        let folder = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "SaveStatusTests-\(id)")
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        defer { for url in [folder, journal] { try? FileManager.default.removeItem(at: url) } }
        let writes = WindowsTests.HeldWrites()
        let app = AppModel(writeFS: writes, journalURL: journal, labsURL: nil, cardTestURL: nil)
        let base = ContinuousClock.now
        let offset = Mutex(Duration.zero)
        app.now = { base + offset.withLock { $0 } }
        let window = app.window(for: "window-1")
        await window.open(folder)
        #expect(window.showsSaveStatus)
        writes.hold()
        #expect(await window.score(.setRating(Rating(5)!), photo: "dsc00001"))
        await waitUntil { if case .pending? = window.status("dsc00001") { true } else { false } }
        offset.withLock { $0 = .milliseconds(500) }
        window.refreshSaving()
        #expect(window.saveSummary == .saved)
        #expect(window.saveState("dsc00001") == nil)
        offset.withLock { $0 = .milliseconds(1100) }
        window.refreshSaving()
        #expect(window.saveSummary == SaveSummary(state: .saving, count: 1))
        #expect(window.saveState("dsc00001") == .saving)
        #expect(window.unsavedBanner == nil, "saving, even slowly, never shows the banner")
        writes.release()
        await app.queue.idle()
        await waitUntil { window.status("dsc00001") == nil }
        #expect(window.saveSummary == SaveSummary(state: .saving, count: 0), "held to a second")
        #expect(window.saveState("dsc00001") == nil)
        offset.withLock { $0 = .milliseconds(2200) }
        window.refreshSaving()
        #expect(window.saveSummary == .saved)
    }

    /// An earlier session's change for a folder no window has open is
    /// listed on the start screen (and stays off a shoot's banner: it's
    /// about that shoot only), until it's discarded.
    @Test func anEarlierChangeElsewhereIsListedUntilDiscarded() async throws {
        let id = UUID().uuidString
        let a = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "SaveStatusTests-A-\(id)")
        let b = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "SaveStatusTests-B-\(id)")
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        defer { for url in [a, b, journalURL] { try? FileManager.default.removeItem(at: url) } }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: b))
        try PendingScoresJournal(url: journalURL).record(.rating(of: Score(rating: Rating(4)!)),
                                                         at: SidecarLocation(folder: b, volume: volume, sidecarName: "DSC00001.xmp"),
                                                         photo: PhotoCheck(captureTime: nil, imageSize: 999), baseline: .empty)
        let app = AppModel(journalURL: journalURL, labsURL: nil, cardTestURL: nil)
        let window = app.window(for: "window-1")
        await app.refreshEarlier()
        let entry = try #require(window.unsavedElsewhere.first)
        #expect(entry.name == b.lastPathComponent && entry.count == 0 && entry.earlier.count == 1)
        await window.open(a)
        #expect(window.unsavedBanner == nil, "another folder's earlier change stays off this shoot's banner")
        #expect(window.saveSummary == .saved)
        #expect(window.unsavedElsewhere.map(\.earlier.count) == [1])
        window.close()
        window.discardEarlierElsewhere(entry.earlier)
        await waitUntil { window.unsavedElsewhere.isEmpty }
        #expect(try PendingScoresJournal(url: journalURL).records.isEmpty)
    }

    /// Two cards' folders of one name (each `100MSDCF`) stay two entries,
    /// told apart by their keys: a Discard for one never reaches the other.
    @Test func sameNamedFoldersStayApart() async throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: "SaveStatusTests-same-\(id)")
        let one = root.appending(path: "a/100MSDCF"), two = root.appending(path: "b/100MSDCF")
        for folder in [one, two] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        defer { for url in [root, journalURL] { try? FileManager.default.removeItem(at: url) } }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: one))
        let journal = try PendingScoresJournal(url: journalURL)
        for folder in [one, two] {
            try journal.record(.rating(of: Score(rating: Rating(4)!)), at: SidecarLocation(folder: folder, volume: volume, sidecarName: "DSC00001.xmp"),
                               photo: PhotoCheck(captureTime: nil, imageSize: 999), baseline: .empty)
        }
        let app = AppModel(journalURL: journalURL, labsURL: nil, cardTestURL: nil)
        let window = app.window(for: "window-1")
        await app.refreshEarlier()
        let entries = window.unsavedElsewhere
        #expect(entries.map(\.name) == ["100MSDCF", "100MSDCF"])
        #expect(Set(entries.map(\.key)).count == 2)
        let first = try #require(entries.first)
        window.discardEarlierElsewhere(first.earlier)
        await waitUntil { window.unsavedElsewhere.count == 1 }
        #expect(window.unsavedElsewhere.first?.key != first.key, "only that card's")
    }

    // MARK: Close shoot while saving

    /// A card that holds each write until released, and is then writable
    /// or locked (a save that fails, red: only the user can settle it; a
    /// pulled card is waited for by itself).
    final class HeldThenLocked: SidecarFileSystem {
        let held = WindowsTests.HeldWrites()
        let locked = Mutex(false)
        func names(in folder: URL) throws(FileSystemError) -> [String] { try held.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try held.fingerprint(of: file) }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try held.read(file, offset: offset, length: length)
        }
        func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try held.volumeIdentity(of: folder) }
        func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
            try held.withFolder(folder, on: volume) { folderNow in
                if locked.withLock({ $0 }) { throw FileSystemError(.create, name: "DSC00001.xmp", code: EROFS) }
                return try body(folderNow)
            }
        }
    }

    /// How far the test has moved the window's clock.
    final class Offset: Sendable {
        private let value = Mutex(Duration.zero)
        func withLock<R>(_ body: (inout Duration) -> R) -> R { value.withLock { body(&$0) } }
    }

    /// A window on a synthetic folder whose writes `fs` holds, with a clock
    /// the test moves.
    /// `quiet`: how long trouble shows only as saving (none: these look at
    /// what shows after).
    func closeSetup(_ fs: some SidecarFileSystem, slowAfter: Duration = .seconds(10), quiet: Duration = .zero) async throws
        -> (app: AppModel, window: WindowModel, offset: Offset, remove: () -> Void) {
        let id = UUID().uuidString
        let folder = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "ClosePrompt-\(id)")
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        let app = AppModel(writeFS: fs, journalURL: journal, labsURL: nil, cardTestURL: nil, slowWritesAfter: slowAfter,
                           reconnectQuiet: quiet)
        let base = ContinuousClock.now
        let offset = Offset()
        app.now = { base + offset.withLock { $0 } }
        let window = app.window(for: "window-1")
        await window.open(folder)
        return (app, window, offset, { for url in [folder, journal] { try? FileManager.default.removeItem(at: url) } })
    }

    func isShoot(_ window: WindowModel) -> Bool { if case .shoot = window.screen { true } else { false } }

    /// A save under a second never asks: Close closes (and the save still lands).
    @Test func aQuickSaveClosesWithoutAsking() async throws {
        let writes = WindowsTests.HeldWrites()
        let s = try await closeSetup(writes)
        defer { s.remove() }
        writes.hold()
        #expect(await s.window.score(.setRating(Rating(5)!), photo: "dsc00001"))
        s.offset.withLock { $0 = .milliseconds(500) }
        s.window.refreshSaving()
        await s.window.requestClose()
        #expect(s.window.closePrompt == nil)
        #expect(!isShoot(s.window))
        writes.release()
        await s.app.queue.idle()
        await waitUntil { s.app.unsettled.isEmpty }
    }

    /// Over a second: Close asks with the count; Close when saved waits,
    /// then closes by itself once the last one lands.
    @Test func aSlowSaveAsksThenClosesWhenSaved() async throws {
        let writes = WindowsTests.HeldWrites()
        let s = try await closeSetup(writes)
        defer { s.remove() }
        writes.hold()
        #expect(await s.window.score(.setRating(Rating(5)!), photo: "dsc00001"))
        #expect(await s.window.score(.setRating(Rating(3)!), photo: "dsc00002"))
        s.offset.withLock { $0 = .milliseconds(1100) }
        s.window.refreshSaving()
        await s.window.requestClose()
        #expect(s.window.closePrompt == .asking(needsYou: 0))
        #expect(s.window.savesLeft == 2)
        #expect(isShoot(s.window))
        s.window.closeWhenSaved()
        #expect(s.window.closePrompt == .whenSaved(needsYou: 0))
        #expect(isShoot(s.window), "still saving")
        writes.release()
        await waitUntil { !isShoot(s.window) }
        #expect(s.window.closePrompt == nil)
        await s.app.queue.idle()
        #expect(s.app.unsettled.isEmpty)
    }

    /// Cancel keeps the shoot; Close now closes at once, and the queue
    /// still saves what was left.
    @Test func cancelKeepsTheShootAndCloseNowLeavesTheSavesRunning() async throws {
        let writes = WindowsTests.HeldWrites()
        let s = try await closeSetup(writes)
        defer { s.remove() }
        writes.hold()
        #expect(await s.window.score(.setRating(Rating(4)!), photo: "dsc00001"))
        s.offset.withLock { $0 = .milliseconds(1100) }
        s.window.refreshSaving()
        await s.window.requestClose()
        s.window.cancelClose()
        #expect(s.window.closePrompt == nil)
        #expect(isShoot(s.window))
        await s.window.requestClose()
        s.window.closeNow()
        #expect(!isShoot(s.window))
        #expect(s.window.closePrompt == nil)
        writes.release()
        await s.app.queue.idle()
        await waitUntil { s.app.unsettled.isEmpty }
    }

    /// A save that fails while waiting to close keeps the shoot open (its
    /// banner red) instead of closing over it.
    @Test func aFailureWhileWaitingKeepsTheShootOpen() async throws {
        let fs = HeldThenLocked()
        let s = try await closeSetup(fs)
        defer { s.remove() }
        fs.held.hold()
        #expect(await s.window.score(.setRating(Rating(2)!), photo: "dsc00001"))
        s.offset.withLock { $0 = .milliseconds(1100) }
        s.window.refreshSaving()
        await s.window.requestClose()
        s.window.closeWhenSaved()
        fs.locked.withLock { $0 = true }
        fs.held.release()
        await waitUntil { s.window.closePrompt == nil }
        #expect(isShoot(s.window))
        #expect(s.window.unsavedBanner?.state == .needsYou)
    }

    /// Only red ("needs you") left: Close closes without asking (the banner
    /// and the start screen show it already).
    @Test func needsYouAloneDoesntAsk() async throws {
        let fs = HeldThenLocked()
        let s = try await closeSetup(fs)
        defer { s.remove() }
        fs.locked.withLock { $0 = true }
        #expect(await s.window.score(.setRating(Rating(1)!), photo: "dsc00001"))
        await waitUntil { s.window.saveCounts.needsYou == 1 }
        s.offset.withLock { $0 = .seconds(5) }
        await s.window.requestClose()
        #expect(s.window.closePrompt == nil)
        #expect(!isShoot(s.window))
    }

    /// A save waiting for a card that isn't answering asks at once, before
    /// a second has passed; the card names it waiting.
    @Test func aWaitingSaveAsksUnderASecond() async throws {
        let writes = WindowsTests.HeldWrites()
        let s = try await closeSetup(writes, slowAfter: .milliseconds(100))
        defer { s.remove() }
        writes.hold()
        #expect(await s.window.score(.setRating(Rating(5)!), photo: "dsc00001"))
        await waitUntil { if case .slow? = s.window.status("dsc00001") { true } else { false } }
        await s.window.requestClose()
        #expect(s.window.closePrompt == .asking(needsYou: 0))
        #expect(s.window.saveCounts.waiting == 1)
        #expect(ClosePromptCard.title(left: 1, state: .waiting, waiting: false) == "1 score waiting to be saved")
        writes.release()
        await waitUntil { !isShoot(s.window) }
        #expect(s.window.closePrompt == nil, "nothing left: it closed")
    }

    /// While Close asks, a tile doesn't open the viewer (nor Export); and a
    /// Close whose answer comes after the viewer opened does nothing.
    @Test func theViewerWaitsWhileCloseAsks() async throws {
        let writes = WindowsTests.HeldWrites()
        let s = try await closeSetup(writes)
        defer { s.remove() }
        writes.hold()
        #expect(await s.window.score(.setRating(Rating(5)!), photo: "dsc00001"))
        s.offset.withLock { $0 = .milliseconds(1100) }
        s.window.refreshSaving()
        await s.window.requestClose()
        #expect(s.window.closePrompt != nil)
        s.window.openViewer(at: "dsc00002", screenPixels: 1000)
        #expect(s.window.viewer == nil)
        s.window.openExport()
        #expect(s.window.export == nil)
        s.window.cancelClose()
        s.window.openViewer(at: "dsc00002", screenPixels: 1000)
        #expect(s.window.viewer != nil)
        await s.window.requestClose()
        #expect(s.window.closePrompt == nil, "the viewer is open: Close isn't the grid's now")
        #expect(isShoot(s.window))
        writes.release()
        await s.app.queue.idle()
    }
}
