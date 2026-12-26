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
        func of(_ s: S, stalled: Bool = false, retrying: Bool = false) -> SaveState {
            SaveState.of(s, stalled: stalled, serverRetrying: retrying)
        }
        #expect(of(.written(Self.fields)) == .saved)
        #expect(of(.pending(intended: Self.fields)) == .saving)
        #expect(of(.pending(intended: Self.fields), stalled: true) == .waiting, "behind a write that isn't answering")
        #expect(of(.pending(intended: Self.fields), retrying: true) == .waiting, "a saved server's round under way")
        #expect(of(.slow(intended: Self.fields, running: true)) == .waiting)
        #expect(of(.slow(intended: Self.fields, running: false)) == .waiting)
        // Amber only where PhotoX provably tries again by itself.
        #expect(of(.failed(Self.io(EHOSTDOWN), intended: Self.fields), retrying: true) == .waiting)
        #expect(of(.failed(.notConfirmed(FileSystemError(.rename, name: "DSC00001.xmp", code: EHOSTDOWN)), intended: Self.fields), retrying: true) == .waiting)
        #expect(of(.failed(Self.io(EHOSTDOWN), intended: Self.fields)) == .needsYou, "no retry scheduled")
        #expect(of(.failed(Self.io(ENEEDAUTH), intended: Self.fields), retrying: true) == .needsYou, "sign-in")
        #expect(of(.failed(Self.io(EIO), intended: Self.fields), retrying: true) == .needsYou)
        #expect(of(.failed(.wrongVolume, intended: Self.fields), retrying: true) == .needsYou)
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
}
