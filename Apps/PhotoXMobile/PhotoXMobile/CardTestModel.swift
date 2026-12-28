import Foundation
import Observation
import PhotoXFiles
import PhotoXIndexing
import PhotoXLabs
import PhotoXModel
import PhotoXSidecar
import StoreKit

/// Whether Labs' Dangerous section is shown: Debug builds, and TestFlight
/// (or Xcode-installed) builds by their App Store environment. Hidden when
/// the environment can't be told, and in App Store builds.
enum LabsGate {
    static func allows(environment: AppStore.Environment?) -> Bool {
        environment == .sandbox || environment == .xcode
    }

    static func dangerousAllowed() async -> Bool {
        #if DEBUG
        return true
        #else
        guard case .verified(let transaction)? = try? await AppTransaction.shared else { return false }
        return allows(environment: transaction.environment)
        #endif
    }
}

/// Labs' card test on the open shoot (see `CardTest`). Every change goes
/// through `WindowModel`, exactly as a tap: the app's journal, write queue,
/// failure banner, replay on reopen and leftover prompt all apply. Each
/// change is pinned to its photo in the shoot the test started on. Until
/// Restore, the app won't let anyone rate the test's photos, so Restore
/// puts every original back.
@MainActor @Observable
final class CardTestModel {
    enum State: Equatable {
        case idle
        case starting
        case running
        /// Stopped by the user, or by a write that didn't go through.
        case stopped(String)
        case restoring
        case restored(Int)
        case failed(String)
    }

    private(set) var state = State.idle
    /// Changes handed to the queue in this run.
    private(set) var sent = 0
    /// The test whose ratings aren't back yet (saved on the device).
    private(set) var unrestored: CardTestRecord?
    /// A saved test is there but can't be read: nothing starts until it can
    /// be, or it's forgotten.
    private(set) var unreadable = false
    private(set) var allowed: Bool
    private let store: CardTestStore
    private var loop: Task<Void, Never>?

    /// `allowed`: tests set it; the app asks `LabsGate` (`checkAllowed`).
    init(url: URL?, allowed: Bool = false) {
        store = CardTestStore(url: url)
        unrestored = store.load()
        unreadable = store.unreadable
        self.allowed = allowed
    }

    /// Reads the saved test again (it couldn't be read before: storage
    /// was busy or locked). Forgetting it stays the other way out.
    func readSavedAgain() {
        guard !busy else { return }
        unrestored = store.load()
        unreadable = store.unreadable
    }

    nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoX/card-test.json")
    }

    func checkAllowed() async {
        if !allowed { allowed = await LabsGate.dangerousAllowed() }
    }

    /// Starting, running or restoring.
    var busy: Bool { state == .starting || state == .running || state == .restoring }

    /// The photos a test on `shoot` would change.
    func candidates(_ shoot: WindowModel.Shoot) -> [IndexedPhoto] { CardTest.candidates(shoot.index.photos) }

    /// Whether the saved test is on `shoot`'s folder.
    func isTested(_ shoot: WindowModel.Shoot) -> Bool {
        unrestored?.matches(folder: shoot.folder, volume: shoot.volume) ?? false
    }

    /// Why a test can't start on the open shoot, or nil.
    func blocked(_ app: WindowModel) -> String? {
        guard allowed else { return "The card test is only in TestFlight builds." }
        guard case .shoot(let shoot) = app.screen else { return "Open a shoot first." }
        guard shoot.subfolders == [""] else { return "The card test runs only on a folder that holds its photos directly." }
        if unreadable { return "The last card test’s saved ratings can’t be read right now. Try again later, or forget it." }
        if unrestored != nil { return "Restore the last card test first." }
        guard let first = candidates(shoot).first else {
            return "No photo here has a sidecar yet. The test changes only existing sidecars: rate a few photos first, then come back."
        }
        if let reason = app.scoringBlocked(first.id) { return reason }
        return nil
    }

    /// Saves the photos' current ratings on the device, then changes their
    /// ratings every `CardTest.interval` until stopped, a write fails or the
    /// shoot changes.
    func start(_ app: WindowModel) async {
        guard !busy, blocked(app) == nil, case .shoot(let shoot) = app.screen, let volume = shoot.volume else { return }
        state = .starting
        // Nothing of the user's own may be waiting: the test's changes would
        // queue behind (or among) them, and the originals must be on disk.
        guard await app.queue.unconfirmed.isEmpty else {
            state = .failed("PhotoX is still saving changes. Start again once they’re saved.")
            return
        }
        guard case .shoot(let now) = app.screen, now.folder == shoot.folder, now.volume == volume, blocked(app) == nil else {
            state = .failed("The open shoot changed. Start again.")
            return
        }
        let picks = candidates(now)
        var entries: [String: CardTestRecord.Entry] = [:]
        for photo in picks {
            entries[photo.photo.sidecarName] = .init(original: Self.original(photo, shown: app.currentScore(photo.id)),
                                                      photo: WindowModel.check(photo))
        }
        let record = CardTestRecord(started: Date(), folder: now.folder, volume: volume, entries: entries)
        do {
            try store.save(record)
        } catch {
            state = .failed("Couldn’t save the current ratings on this device (\(error)), so nothing was changed.")
            return
        }
        unrestored = record
        sent = 0
        state = .running
        let pins = picks.map { (id: $0.id, pin: WindowModel.CardTestPin(folder: now.folder, photo: WindowModel.check($0))) }
        loop = Task { [weak self, weak app] in
            var round = 0
            while !Task.isCancelled {
                for photo in pins {
                    guard let self, let app, !Task.isCancelled else { return }
                    if let problem = self.problem(app, pins.map(\.id)) {
                        self.halt(problem)
                        return
                    }
                    guard await app.score(.setRating(CardTest.rating(round: round)), photo: photo.id, pin: photo.pin) else {
                        self.halt(app.cardTestError ?? "A change couldn’t be saved.")
                        return
                    }
                    self.sent += 1
                    try? await Task.sleep(for: CardTest.interval)
                }
                round += 1
            }
        }
    }

    /// The sidecar's own rating text when nothing changed it since it was
    /// read ("0" and none both show as unrated); else what's shown.
    private static func original(_ photo: IndexedPhoto, shown: Score) -> String? {
        let indexed = photo.sidecar.fields
        return indexed?.score == shown ? indexed?.rating : SidecarFields(shown).rating
    }

    /// A test photo whose write failed, conflicts or left a temp file.
    private func problem(_ app: WindowModel, _ ids: [String]) -> String? {
        guard ids.contains(where: app.photoNeedsAttention) else { return nil }
        return "A write didn’t go through (see the banner). Replug the card or reconnect the share, then Restore here."
    }

    /// Ends the run with `why`, unless it already ended another way.
    private func halt(_ why: String) {
        if state == .running { state = .stopped(why) }
    }

    /// Cancels the run and waits until its last change is handed over.
    private func endLoop() async {
        let running = loop
        loop = nil
        running?.cancel()
        await running?.value
    }

    func stop() {
        loop?.cancel()
        halt("Stopped.")
    }

    /// Puts every test photo's original rating back, waits for the writes,
    /// and forgets the saved test once each one is confirmed on disk. Not
    /// gated: a saved test stays restorable in any build.
    func restore(_ app: WindowModel) async {
        guard unrestored != nil, state != .starting, state != .restoring,
              case .shoot(let shoot) = app.screen, let volume = shoot.volume, isTested(shoot) else { return }
        state = .restoring
        await endLoop()
        guard let record = unrestored else {
            state = .idle
            return
        }
        // Writes stopped by a pulled card wait for a retry; the card is back.
        // Each write checks it's still the same photo first.
        await app.queue.retryWaiting()
        var notHere = 0
        var locations: [SidecarLocation] = []
        for (sidecarName, entry) in record.entries.sorted(by: { $0.key < $1.key }) {
            guard let photo = shoot.index.photos.first(where: { $0.photo.sidecarName == sidecarName }),
                  WindowModel.check(photo) == entry.photo, case .fields = photo.sidecar else {
                notHere += 1
                continue
            }
            let pin = WindowModel.CardTestPin(folder: shoot.folder, photo: entry.photo)
            guard await app.setRating(entry.original, photo: photo.id, pin: pin) else {
                state = .failed(app.cardTestError ?? "A rating couldn’t be put back.")
                return
            }
            locations.append(SidecarLocation(folder: shoot.folder, volume: volume, sidecarName: sidecarName))
        }
        await app.queue.idle()
        guard notHere == 0 else {
            state = .failed("\(notHere) of the test’s photos aren’t in this folder (or aren’t the same photos), so their ratings weren’t put back. Forget the test if they’re gone.")
            return
        }
        let unconfirmed = await app.queue.unconfirmed
        let waiting = locations.filter { unconfirmed[$0] != nil }.count
        guard waiting == 0 else {
            state = .failed("Not every rating is back yet (\(waiting) waiting). Replug the card, or resolve them in the banner (open the folder again where it says so), then tap Restore again.")
            return
        }
        guard case .shoot(let still) = app.screen, still.folder == shoot.folder else {
            state = .failed("The shoot changed while restoring. Open it again and tap Restore.")
            return
        }
        do {
            try store.clear()
        } catch {
            state = .failed("The ratings are back, but the saved test couldn’t be removed from this device (\(error)).")
            return
        }
        unrestored = nil
        state = .restored(locations.count)
    }

    /// Forgets the saved test without restoring (the card is gone for good,
    /// or the record can't be read). Its photos can be rated again.
    func forget() async {
        guard state != .restoring, state != .starting else { return }
        await endLoop()
        do {
            try store.clear()
        } catch {
            state = .failed("Couldn’t remove the saved test from this device (\(error)).")
            return
        }
        unrestored = nil
        unreadable = false
        state = .idle
    }
}
