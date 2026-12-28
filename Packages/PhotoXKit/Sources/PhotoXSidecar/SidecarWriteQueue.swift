import Foundation
import PhotoXFiles
import PhotoXModel

/// What the queue needs from the app: folder access and background time.
public protocol SidecarQueueHost: Sendable {
    /// Starts security-scoped access to `folder`; balanced by `endAccess`.
    func beginAccess(to folder: URL)
    func endAccess(to folder: URL)
    /// Asks the system for time to finish writes in the background.
    func beginBackgroundWork()
    func endBackgroundWork()
}

/// Every sidecar change goes through this queue (CLAUDE.md invariant 4):
/// journaled, written immediately, one at a time, retried, never
/// fire-and-forget.
///
/// A photo's **pending** changes (not yet confirmed on disk, merged field
/// by field, the latest winning) have one copy: the journal. Every change
/// is saved there before it's queued, or refused (a journal whose file
/// couldn't be opened refuses them all), and a field leaves it only once a
/// write of it is verified, so it is never lost while a write is in
/// flight, failed, or stopped by a conflict. The queue writes only the
/// records of photos it holds; a record it didn't take on (another photo's
/// under the name, or one that can't be matched) is left for the user, and
/// a change for that name is refused until the user discards it.
///
/// Per photo it holds, the queue keeps:
/// - **baseline:** what it knows to be on disk (first from the app, then
///   from its own results), passed to `SidecarWriter` as `expected`.
/// - **blocked:** a conflict (the sidecar changed elsewhere), a leftover
///   temp file, or a failure. Nothing is written for that photo until the
///   user decides (`resolve`), or, for a failure, `retryWaiting()` or the
///   folder being opened again (`replayJournal`). New changes are still
///   journaled meanwhile.
///
/// While it has work for a folder the queue holds that folder's access, and
/// while it has any work, background time.
public actor SidecarWriteQueue {
    public enum Status: Sendable, Equatable {
        case pending(intended: SidecarFields)
        case written(SidecarFields)
        /// Retries used up, a permanent error, the folder gone or on another
        /// card, or the photo's file changed (`notTheSamePhoto`). Opening the
        /// folder again tries again; so does `retryWaiting()`, except after
        /// `notTheSamePhoto`.
        case failed(SidecarWriteError, intended: SidecarFields)
        /// The sidecar changed outside PhotoX; nothing written.
        case changedElsewhere(onDisk: SidecarFields, intended: SidecarFields)
        /// An interrupted write's temp file needs Apply or Discard first.
        case leftover(LeftoverTemp, intended: SidecarFields)
        /// A write ran longer than `slowAfter` (the card, drive or share isn't
        /// answering). `running`: it's still going and may still land; writes
        /// for other photos wait behind it. Not running: that attempt hung
        /// and failed, and the photo waits to retry. Reported until a write
        /// of this photo succeeds, a failure needs the user (`failed` and
        /// the like), or the user retries (a fresh attempt).
        case slow(intended: SidecarFields, running: Bool)
    }

    public struct Event: Sendable, Equatable {
        public let location: SidecarLocation
        public let status: Status
        /// The photo's changes not yet confirmed (empty when written).
        public let pending: SidecarIntent
        /// What the queue knows to be on disk for the photo.
        public let baseline: SidecarFields
    }

    /// What `replayJournal` found and couldn't queue.
    public struct ReplayLeftovers: Sendable, Equatable {
        /// Another photo has the name now, or the photo is gone: never written.
        public var differentPhoto: [PendingScore] = []
        /// The photo's sidecar can't be read: kept until it can.
        public var unreadableSidecar: [PendingScore] = []
        /// Whether the photo now at the name is the one the change was made
        /// on isn't certain (`PhotoCheck.sameAs`): the file may have changed
        /// or be another photo's, so it's never written; kept until a later
        /// open can tell, or the user discards it.
        public var unidentified: [PendingScore] = []
    }

    /// The user's answer to a conflict or leftover.
    public enum Resolution: Sendable, Equatable {
        /// Keep what's on disk (`onDisk`); forget this photo's pending changes.
        case keepDisk(onDisk: SidecarFields)
        /// Write the pending changes over what's on disk now (`onDisk`).
        case writeMine(onDisk: SidecarFields)
        /// Forget the pending changes; the photo keeps what the queue knows
        /// to be on disk. After a write that may have landed, the worker
        /// first reads what the sidecar holds and the photo keeps that; if
        /// it can't be read, the photo waits (failed) for `retryWaiting()`.
        case discardChange
        /// A failure with nothing pending (`canForget`), such as a sidecar
        /// that couldn't be checked after a `discardChange` (card gone for
        /// good): stop waiting. The queue forgets the photo; a later change
        /// is checked against the disk as any other.
        case forget
        /// Leftover: remove the temp file, then write the pending changes.
        case discardLeftover
        /// Leftover: queue what the interrupted write intended (merged under
        /// any newer changes), remove the temp file, then write.
        case applyLeftover
        /// Leftover that's the sidecar's only copy (`LeftoverTemp.isOnlyCopy`):
        /// rename it into place as the sidecar (never over one that
        /// appeared), then write the pending changes over it as usual.
        case restoreLeftover
    }

    /// The photo's image file as the folder showed it, checked before each
    /// write of its sidecar (`SidecarWriter.write(mainFile:)`).
    public enum MainFile: Sendable, Equatable {
        /// Not checked (callers that don't identify photos: tools, tests).
        case unchecked
        /// Written only while the file is still there with this size and,
        /// give or take `FileFingerprint.timeTolerance`, this modification
        /// time.
        case file(FileFingerprint)
        /// Its size couldn't be read: never written until opening the
        /// folder again finds it (fails closed).
        case unknown
    }

    private enum Blocked: Equatable {
        case failed(SidecarWriteError)
        case changedElsewhere(onDisk: SidecarFields)
        case leftover(LeftoverTemp)
    }

    private struct PhotoState {
        var baseline: SidecarFields
        var photo: PhotoCheck
        var inFlight = false
        var blocked: Blocked?
        var attempts = 0
        var retryAt: ContinuousClock.Instant?
        /// A resolution the worker carries out before writing: a leftover's,
        /// or `.discardChange`'s read of the sidecar.
        var leftoverAction: Resolution?
        /// What an attempt that failed after its rename may have put on
        /// disk: finding exactly that is our own write, not a conflict.
        var mayHaveLanded: SidecarFields?
        /// Its image file as the folder showed it (memory only, never in the
        /// journal).
        var mainFile = MainFile.unchecked
        /// Its last write found another photo under the name (or couldn't
        /// check: `notTheSamePhoto`), so it isn't retried until opening the
        /// folder again finds the same photo (`replayJournal`).
        var recheck = false
        /// A write ran longer than `slowAfter`; reported (`Status.slow`) until
        /// a write of this photo succeeds, it's blocked, or the user retries.
        var slow = false
        /// The attempt in flight has run longer than `slowAfter` (reset as
        /// each attempt starts): only then is the photo's write `running`.
        var hanging = false
        /// The last attempt's create of its temp file got no reply (timed
        /// out, connection lost): it may have made it, empty, and the retry
        /// removes it if it is (`SidecarWriter.write(removeEmptyTemp:)`).
        var createCutOff = false
        /// Fields a leftover's Apply added that couldn't be taken back out
        /// (its temp file stayed, and the journal refused the undo): a
        /// later Discard of the leftover takes them out first. Forgotten
        /// once the temp file is gone, a write is verified, or the user sets
        /// the field again. Memory only: after a relaunch the journal holds
        /// them as the user's change (the Apply was chosen; only its undo
        /// failed), and they're written once the leftover is settled.
        var fromLeftover = SidecarIntent()
        /// Fields the running Apply added (nothing newer was pending for
        /// them), taken back out if it fails. A tap meanwhile takes its
        /// fields out of this: the user's value stays even if it's the
        /// leftover's.
        var applying = SidecarIntent()
        /// The leftover the user decided on (Apply, Discard or Restore), as shown:
        /// a different one found when the worker gets to it (another
        /// device's interrupted write replaced it) is shown again instead.
        var leftoverShown: LeftoverTemp?
    }

    private let fs: any SidecarFileSystem
    private let host: any SidecarQueueHost
    private let journal: PendingScoresJournal
    private let retryDelays: [Duration]
    private let now: @Sendable () -> Date
    private let slowAfter: Duration
    private let clock = ContinuousClock()
    /// Where this queue's file I/O runs: its own thread, off Swift's pool,
    /// so reads stuck elsewhere (a dropped share) never hold up a write.
    private let io = DispatchQueue(label: "photox.io.sidecars", qos: .userInitiated)

    private var photos: [SidecarLocation: PhotoState] = [:]
    /// Where each folder was last opened (`replayJournal`, `forgetSettled`):
    /// the path its sidecars are written at, events name and access is held
    /// for, whatever path a change was made at (a share the Files app
    /// reconnected comes back under another one).
    private var folderNow: [SidecarLocation.FolderKey: URL] = [:]
    /// Photos with work, oldest first.
    private var order: [SidecarLocation] = []
    private var accessed: Set<URL> = []
    private var working = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// The worker's sleep until the next retry; new work cuts it short.
    private var sleeper: Task<Void, Never>?
    /// Counts the worker's runs of `process`, so a late watch of an earlier
    /// run marks nothing.
    private var run = 0
    /// Verified writes the journal couldn't take (its storage failed):
    /// what each sidecar now holds. Paid before any other journal change
    /// (one that can't pay them is refused), so a stale record can't outlive
    /// them: after a relaunch it would be written again over a sidecar
    /// changed back meanwhile. Replay reads records less what these settled.
    /// A verified write's own confirm joins them and is paid after them (so
    /// does replay's removal of a record already on disk, if it fails).
    /// One change goes ahead unpaid, as it can't bring back a settled
    /// field: replay's removal of a record the sidecar already holds (a
    /// removal settles everything an owed confirm would; a confirm owed for
    /// a photo with no record is a no-op).
    /// Per photo, oldest first: confirmed in that order, as the journal
    /// would have, so a later one never takes back what an earlier one
    /// settled (a field the sidecar held at the first and not at the
    /// second, another app having changed it since).
    private var confirmsOwed: [SidecarLocation: [SidecarFields]] = [:]

    public nonisolated let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    public init(fs: any SidecarFileSystem, host: any SidecarQueueHost, journal: sending PendingScoresJournal,
                retryDelays: [Duration] = [.milliseconds(200), .milliseconds(600), .seconds(2), .seconds(5)],
                slowAfter: Duration = .seconds(10),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.fs = fs
        self.host = host
        self.journal = journal
        self.retryDelays = retryDelays
        self.slowAfter = slowAfter
        self.now = now
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    // MARK: API

    /// Queues `intent` for the photo whose sidecar is at `location`.
    /// `shownOnDisk`: the sidecar fields the app read and showed; used only
    /// until the queue has its own knowledge of this photo, and to decide
    /// whether an earlier session's change for it, not replayed yet, is
    /// already on disk (forgotten) or is taken on with this one (written
    /// against the baseline it was made on). Throws when the
    /// change can't be saved to the journal: then it must not be applied.
    /// Also throws (`EEXIST`) when an unsaved change under this name is
    /// another photo's (`photo`), or may be.
    public func enqueue(_ intent: SidecarIntent, at location: SidecarLocation, shownOnDisk: SidecarFields,
                        photo: PhotoCheck, mainFile: MainFile = .unchecked) throws(PendingScoresJournal.Failure) {
        guard !intent.isEmpty else { return }
        try payConfirmsOwed()
        var state = photos[location] ?? PhotoState(baseline: shownOnDisk, photo: photo)
        // Another photo under this name (e.g. reshot after a format) never
        // joins this one's unsaved change: the user settles that one first.
        if !state.photo.joins(photo) { throw PendingScoresJournal.Failure(code: EEXIST) }
        // Journaled before it's queued, or not at all.
        if photos[location] == nil, let earlier = journal.records[location] {
            // An earlier session's record the queue didn't take on: decided
            // as replay would, over the sidecar as shown.
            switch earlier.replay(photo: photo, onDisk: shownOnDisk) {
            case .write, .changedElsewhere:
                // This photo's, not written yet: taken on with this change,
                // against the baseline it was made on.
                state = PhotoState(baseline: earlier.baseline, photo: earlier.photo)
            case .done:
                // Already on disk: the record goes; this change is a plain one.
                try journal.remove(location)
            case .differentPhoto, .unidentified:
                // Left for the user: never merged into nor replaced.
                throw PendingScoresJournal.Failure(code: EEXIST)
            }
        }
        try journal.record(intent, at: location, photo: state.photo, baseline: state.baseline, now: now())
        if state.mainFile == .unchecked { state.mainFile = mainFile }
        // A field the user sets again is theirs: a Discard of the leftover
        // never takes it out.
        if intent.rating != nil { state.fromLeftover.rating = nil; state.applying.rating = nil }
        if intent.label != nil { state.fromLeftover.label = nil; state.applying.label = nil }
        photos[location] = state
        if !order.contains(location) { order.append(location) }
        emit(location)
        updateAccess()
        startIfIdle()
    }

    /// Whether `.forget` applies to a photo with `status` and `pending`
    /// changes (what a screen shows it for): a failure with nothing pending.
    public static func canForget(_ status: Status, pending: SidecarIntent) -> Bool {
        if case .failed = status { return pending.isEmpty }
        return false
    }

    /// The user's decision for a blocked photo (a conflict, leftover or
    /// failure). Returns false, changing nothing, when the photo isn't
    /// blocked (e.g. a retry already started).
    @discardableResult
    public func resolve(_ location: SidecarLocation, _ resolution: Resolution) -> Bool {
        guard var state = photos[location], state.blocked != nil, !state.inFlight else { return false }
        switch resolution {
        case .keepDisk, .discardChange:
            // Forget the change in the journal first: a record left there
            // would be written again after a relaunch.
            do {
                try payConfirmsOwed()
                try journal.remove(location)
            } catch { return false }
            state.fromLeftover = SidecarIntent()
            if case .keepDisk(let onDisk) = resolution { state.baseline = onDisk }
            // No write follows: a later one is a new write, not this one's retry.
            state.createCutOff = false
            state.blocked = nil
            state.slow = false
            state.recheck = false
            state.attempts = 0
            state.retryAt = nil
            if resolution == .discardChange, state.mayHaveLanded != nil {
                // The failed write may be on disk: the worker reads what is.
                state.leftoverAction = .discardChange
            } else {
                state.mayHaveLanded = nil
            }
            photos[location] = state
            emit(location)
            forgetIfDone(location)
            updateAccess()
            startIfIdle()
            return true
        case .forget:
            // Nothing pending: nothing of it to write, nothing lost.
            guard Self.canForget(status(location, state), pending: pending(location)) else { return false }
            photos[location] = nil
            order.removeAll { $0 == location }
            continuation.yield(Event(location: current(location), status: .written(state.baseline), pending: SidecarIntent(),
                                     baseline: state.baseline))
            updateAccess()
            return true
        case .writeMine(let onDisk):
            state.baseline = onDisk
            state.blocked = nil
            state.slow = false
        case .discardLeftover, .applyLeftover, .restoreLeftover:
            guard case .leftover(let shown) = state.blocked else { return false }
            // Restored only when it's the only copy; never applied then (that
            // would remove it).
            if resolution == .restoreLeftover, !shown.isOnlyCopy { return false }
            if resolution == .applyLeftover, shown.isOnlyCopy { return false }
            state.leftoverShown = shown
            if resolution == .discardLeftover, !state.fromLeftover.isEmpty {
                // An earlier Apply's fields that couldn't be undone: out
                // first, in the journal too, or the Discard waits.
                let undone = Self.without(state.fromLeftover, from: pending(location))
                do {
                    try payConfirmsOwed()
                    try journal.set(undone, at: location, photo: state.photo, baseline: state.baseline, now: now())
                } catch { return false }
                state.fromLeftover = SidecarIntent()
            }
            state.blocked = nil
            state.slow = false
            state.leftoverAction = resolution
        }
        state.attempts = 0
        state.retryAt = nil
        photos[location] = state
        if !order.contains(location) { order.append(location) }
        emit(location)
        updateAccess()
        startIfIdle()
        return true
    }

    /// After a folder is opened: retries its failed writes for photos still
    /// there, lets go of changes for photos that aren't, and picks up the
    /// journal's unsaved changes for
    /// it. `current` maps each photo's sidecar name to the photo now there
    /// and its sidecar fields as just read (nil fields: unreadable, kept
    /// for later). Changes the sidecar already holds are forgotten; the
    /// rest are queued against the baseline they were made on, so the
    /// writer's checks decide (written, or a conflict for the user).
    /// Returns the records it couldn't queue (`ReplayLeftovers`).
    /// `mainFiles`: each photo's image file as just indexed, by sidecar
    /// name (missing: its size couldn't be read); nil when the caller
    /// doesn't identify files (`MainFile.unchecked`). `notShown`: sidecar
    /// names, lowercased, of files that are there but not in `current` because this
    /// opening doesn't show them (`ShootIndex.notShown`): their changes
    /// aren't touched, nor returned.
    @discardableResult
    public func replayJournal(in folder: URL, on volume: VolumeIdentity,
                              current: [String: (photo: PhotoCheck, onDisk: SidecarFields?)],
                              mainFiles: [String: FileFingerprint]? = nil,
                              notShown: Set<String> = []) -> ReplayLeftovers {
        func isNotShown(_ name: String) -> Bool { current[name] == nil && notShown.contains(name.lowercased()) }
        func mainFile(_ name: String) -> MainFile {
            guard let mainFiles else { return .unchecked }
            return mainFiles[name].map { .file($0) } ?? .unknown
        }
        // Written there from now on, whatever path a change was made at.
        let key = SidecarLocation.folderKey(folder, volume)
        folderNow[key] = folder
        try? payConfirmsOwed()
        // Photos the queue holds here from earlier in the session (their
        // writes failed or wait): is the same photo still under the name?
        for (location, state) in photos where location.folderKey == key && !state.inFlight && !isNotShown(location.sidecarName) {
            let photo = state.photo
            let now = current[location.sidecarName]
            if let now, photo.sameAs(now.photo) == true {
                // The same photo: its file as just indexed is what writes check.
                var checked = state
                if mainFiles != nil { checked.mainFile = mainFile(location.sidecarName) }
                checked.recheck = false
                // A failed write here is tried again now the folder is back
                // (each write checks the photo first). Conflicts and
                // leftovers still wait for the user.
                if case .failed? = checked.blocked {
                    checked.blocked = nil
                    checked.attempts = 0
                    checked.retryAt = nil
                    if !order.contains(location) { order.append(location) }
                }
                if checked.mainFile != state.mainFile || checked.blocked != state.blocked || checked.recheck != state.recheck {
                    photos[location] = checked
                    emit(location)
                }
                continue
            }
            // Another photo, none, or can't tell: let it go. Its change stays
            // in the journal and is left for the user below, as after a
            // relaunch; the photo shows what's on disk now.
            photos[location] = nil
            order.removeAll { $0 == location }
            let shown = now?.onDisk ?? .empty
            continuation.yield(Event(location: self.current(location), status: .written(shown), pending: SidecarIntent(), baseline: shown))
        }
        var left = ReplayLeftovers()
        for stored in journal.records(in: folder, on: volume) {
            // Less what a verified write settled, if the journal couldn't
            // take that yet: never written again.
            guard let record = lessOwed(stored), !isNotShown(record.location.sidecarName) else { continue }
            // Keyed by the caller's folder URL, which carries its access.
            let location = SidecarLocation(folder: folder, volume: volume, sidecarName: record.location.sidecarName)
            guard photos[location] == nil else { continue }   // already known this session
            guard let now = current[record.location.sidecarName] else {
                left.differentPhoto.append(record)
                continue
            }
            guard let onDisk = now.onDisk else {
                left.unreadableSidecar.append(record)
                continue
            }
            switch record.replay(photo: now.photo, onDisk: onDisk) {
            case .done:
                // Already on disk: nothing is written for it. If the journal
                // can't take that now, it's owed like a verified write's
                // confirm (paid before the next change to the journal).
                do { try journal.remove(record.location) } catch { confirmsOwed[record.location, default: []].append(onDisk) }
            case .write, .changedElsewhere:
                var taken = PhotoState(baseline: record.baseline, photo: record.photo)
                taken.mainFile = mainFile(record.location.sidecarName)
                photos[location] = taken
                if !order.contains(location) { order.append(location) }
                emit(location)
            case .differentPhoto:
                left.differentPhoto.append(record)
            case .unidentified:
                left.unidentified.append(record)
            }
        }
        updateAccess()
        startIfIdle()
        return left
    }

    /// A folder is about to be opened and its sidecars read: forgets what
    /// the queue remembers of photos there that are settled (nothing
    /// pending, nothing blocked, no write running), so the fresh read wins
    /// over a baseline from earlier in the session (another app may have
    /// changed the sidecar since). Call it before the read: what settles
    /// after it is newer than the read and is kept. Photos with work keep
    /// their state.
    public func forgetSettled(in folder: URL, on volume: VolumeIdentity) {
        let key = SidecarLocation.folderKey(folder, volume)
        folderNow[key] = folder
        for (location, s) in photos where location.folderKey == key
            && pending(location).isEmpty && s.blocked == nil && !s.inFlight && s.leftoverAction == nil {
            photos[location] = nil
            order.removeAll { $0 == location }
        }
        // Access follows the folder to the path it's at now.
        updateAccess()
    }

    /// Re-emits, on the event stream, every photo the queue knows in
    /// `folder` on `volume`: settled ones as `.written` with what's on disk,
    /// the rest with their status and pending changes. One ordered channel
    /// for a screen opening on the folder: nothing it receives can be
    /// overtaken by an older snapshot.
    public func announce(in folder: URL, on volume: VolumeIdentity) {
        let key = SidecarLocation.folderKey(folder, volume)
        for location in photos.keys where location.folderKey == key {
            emit(location)
        }
    }

    /// Each unsettled photo in `folder` on `volume`: its status, pending
    /// changes and known disk state (for a screen opening on it).
    public func snapshot(in folder: URL, on volume: VolumeIdentity) -> [Event] {
        let key = SidecarLocation.folderKey(folder, volume)
        return photos.compactMap { location, state in
            guard location.folderKey == key else { return nil }
            let pending = self.pending(location)
            guard !pending.isEmpty || state.blocked != nil else { return nil }
            return Event(location: current(location), status: status(location, state), pending: pending, baseline: state.baseline)
        }
    }

    /// Forgets journal records the user discarded, each as it was shown
    /// (e.g. for a photo that is no longer there). Returns the locations
    /// no longer in the journal. A record the queue took on meanwhile (its
    /// photo is queued again) stays, with its photo; so does one whose
    /// change isn't the one shown any more (a tap in another window), to
    /// be shown again.
    @discardableResult
    public func discardJournalRecords(_ shown: [PendingScore]) throws(PendingScoresJournal.Failure) -> [SidecarLocation] {
        try payConfirmsOwed()
        var done: [SidecarLocation] = []
        for record in shown where photos[record.location] == nil {
            guard let current = journal.records[record.location] else {
                // Already gone (an owed confirm settled it): nothing to discard.
                done.append(record.location)
                continue
            }
            // An owed confirm paid since it was shown dates the record anew:
            // only the change itself must be the one shown.
            guard Self.sameChange(current, record) else { continue }
            try journal.remove(record.location)
            done.append(record.location)
        }
        return done
    }

    /// The same change for the same photo, whenever it was last updated.
    static func sameChange(_ a: PendingScore, _ b: PendingScore) -> Bool {
        a.location == b.location && a.photo == b.photo && a.intent == b.intent && a.baseline == b.baseline
    }

    /// Throws away everything the queue holds for `folder`, on any volume:
    /// pending changes, blocked photos and their journal records, including
    /// records from an earlier session. Only for a folder whose changes the
    /// user has chosen not to keep: the demo shoot, which says "not saved"
    /// and whose End deletes it. Each dropped photo is announced as settled,
    /// so no screen keeps showing it as unsaved. A photo whose write is
    /// running is left alone (with its journal record); then this returns
    /// false and should be called again once that write is done (`idle()`).
    /// True: nothing is left there.
    @discardableResult
    public func discardFolder(_ folder: URL) throws(PendingScoresJournal.Failure) -> Bool {
        try payConfirmsOwed()
        var running: Set<String> = []
        for (location, state) in photos where SidecarLocation.sameFolder(location.folder, folder) {
            if state.inFlight {
                running.insert(location.sidecarName)
                continue
            }
            try journal.remove(location)
            photos[location] = nil
            order.removeAll { $0 == location }
            continuation.yield(Event(location: current(location), status: .written(state.baseline), pending: SidecarIntent(),
                                     baseline: state.baseline))
        }
        for location in journal.records.keys
        where SidecarLocation.sameFolder(location.folder, folder) && !running.contains(location.sidecarName) {
            try journal.remove(location)
        }
        // A retry delay for a dropped photo needn't hold the worker.
        sleeper?.cancel()
        updateAccess()
        return running.isEmpty
    }

    /// Folders with changes in the journal (a demo run left from an earlier
    /// launch shows up here even once its folder is gone).
    public var journaledFolders: Set<URL> {
        Set(journal.records.keys.map(\.folder))
    }

    /// Journal records for photos the queue doesn't hold: changes an earlier
    /// session left for a folder not opened since (replay takes them on
    /// when it is), and those replay left for the user. Less what an owed
    /// confirm settled (its baseline is then what that confirm found on
    /// disk). By folder, then name. To list them; only the user discards
    /// them (`discardJournalRecords`, which keeps any taken on or changed
    /// meanwhile).
    public var recordsNotTakenOn: [PendingScore] {
        journal.records.values.compactMap { photos[$0.location] == nil ? lessOwed($0) : nil }
            .sorted { ($0.location.folder.path, $0.location.sidecarName) < ($1.location.folder.path, $1.location.sidecarName) }
    }

    /// Why every change is refused, if it is: the journal couldn't be
    /// opened, or saving stopped for this session (a failed append that
    /// couldn't be taken back). Lasts until PhotoX restarts; a screen keeps
    /// showing it rather than each refused tap.
    public var journalRefusal: PendingScoresJournal.Failure? { journal.refusal }

    /// Tries every failed photo again (call when the folder is back).
    /// Conflicts and leftovers stay until resolved, and so do writes that
    /// found another photo under the name (`recheck`): those wait for the
    /// folder to be opened again. Every write checks the photo is still the
    /// one the folder showed, so a pulled and replaced card is safe.
    /// `include` limits it to some photos (those on a card or server found
    /// back); the others keep waiting. It's given each photo's location as
    /// events report it (a reconnected share's folder at its path now).
    public func retryWaiting(where include: @Sendable (SidecarLocation) -> Bool = { _ in true }) {
        for (location, var state) in photos {
            guard case .failed? = state.blocked, !state.recheck, include(current(location)) else { continue }
            state.blocked = nil
            state.slow = false
            state.attempts = 0
            state.retryAt = nil
            photos[location] = state
            if !order.contains(location) { order.append(location) }
            emit(location)
        }
        updateAccess()
        startIfIdle()
    }

    /// Changes not yet confirmed on disk, by photo: queued, in flight,
    /// failed, or waiting for a decision.
    public var unconfirmed: [SidecarLocation: SidecarIntent] {
        var out: [SidecarLocation: SidecarIntent] = [:]
        for location in photos.keys {
            let pending = self.pending(location)
            if !pending.isEmpty { out[location] = pending }
        }
        return out
    }

    /// A photo's changes not yet confirmed on disk: the journal's record
    /// for it, less what an owed confirm settled (`lessOwed`). The journal
    /// is their one copy. Only for photos the queue holds (`photos`): a
    /// record it didn't take on is left for the user, never written.
    private func pending(_ location: SidecarLocation) -> SidecarIntent {
        guard !journal.records.isEmpty, let record = journal.records[location], photos[location] != nil else {
            return SidecarIntent()
        }
        return lessOwed(record)?.intent ?? SidecarIntent()
    }

    /// The current status of each photo that isn't settled.
    public var statuses: [SidecarLocation: Status] {
        var out: [SidecarLocation: Status] = [:]
        for (location, state) in photos where !pending(location).isEmpty || state.blocked != nil {
            out[location] = status(location, state)
        }
        return out
    }

    /// Returns once nothing is being written or waiting for a retry delay.
    public func idle() async {
        if !working { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: Worker

    private func startIfIdle() {
        if working {
            // New work: cut a retry-delay sleep short.
            sleeper?.cancel()
            return
        }
        guard nextReady() != nil || nextRetry() != nil else { return }
        working = true
        host.beginBackgroundWork()
        Task { await self.drain() }
    }

    /// The oldest photo with pending work that isn't blocked or in a delay.
    private func nextReady() -> SidecarLocation? {
        let t = clock.now
        return order.first { location in
            guard let s = photos[location], !s.inFlight, s.blocked == nil else { return false }
            guard !pending(location).isEmpty || s.leftoverAction != nil else { return false }
            return s.retryAt.map { $0 <= t } ?? true
        }
    }

    private func nextRetry() -> ContinuousClock.Instant? {
        // Only photos in the work order are ever written (`nextReady`).
        order.compactMap { location -> ContinuousClock.Instant? in
            guard let s = photos[location], s.blocked == nil, !pending(location).isEmpty else { return nil }
            return s.retryAt
        }.min()
    }

    private func drain() async {
        while true {
            try? payConfirmsOwed()
            guard let location = nextReady() else {
                // Only photos in a retry delay are left: wait for the first.
                guard let at = nextRetry() else { break }
                let clock = self.clock
                let sleep = Task { _ = try? await clock.sleep(until: at) }
                sleeper = sleep
                await sleep.value
                sleeper = nil
                continue
            }
            await process(location)
            updateAccess()
        }
        working = false
        host.endBackgroundWork()
        let waiters = idleWaiters
        idleWaiters = []
        for w in waiters { w.resume() }
    }

    private func process(_ location: SidecarLocation) async {
        guard var state = photos[location] else { return }
        // A write that runs too long is reported (`Status.slow`) until it
        // returns; it is never timed out or abandoned: it may still land.
        run += 1
        let watch = Task { [slowAfter, run] in
            try? await Task.sleep(for: slowAfter)
            if !Task.isCancelled { self.markSlow(location, run: run) }
        }
        defer { watch.cancel() }
        state.inFlight = true
        state.hanging = false
        let action = state.leftoverAction
        state.leftoverAction = nil
        photos[location] = state
        let fs = self.fs
        // The path the folder was last opened at.
        let target = current(location)

        if action == .discardChange {
            // Discarded after a write that may have landed: what's there now?
            let read: Result<SidecarFields, any Error> = await BlockingIO.run(on: io) {
                Result { try SidecarWriter.fields(at: target, using: fs) }
            }
            state = photos[location]!
            switch read {
            case .success(let onDisk):
                // With nothing pending the photo shows what's there. A newer
                // change takes only our own write (or no change) as its base:
                // anything else is the writer's conflict to report.
                if pending(location).isEmpty || onDisk == state.mayHaveLanded || onDisk == state.baseline {
                    state.baseline = onDisk
                    state.mayHaveLanded = nil
                }
            case .failure(let error):
                // Unread (card out): the photo can't show what's there, so it
                // waits, shown as failed, and `retryWaiting()` reads again. Any
                // newer change waits with it.
                state.leftoverAction = .discardChange
                state.inFlight = false
                state.slow = false
                state.blocked = .failed(error as? SidecarWriteError
                    ?? .io(FileSystemError(.read, name: location.sidecarName, code: EIO)))
                photos[location] = state
                emit(location)
                return
            }
            if pending(location).isEmpty {
                state.inFlight = false
                state.slow = false
                photos[location] = state
                emit(location)
                forgetIfDone(location)
                return
            }
            photos[location] = state
            emit(location)
        } else if action == .restoreLeftover {
            // The leftover that's the sidecar's only copy, as shown, renamed
            // into place; then any pending change is written over it below.
            let shown = state.leftoverShown?.intended ?? nil
            state.leftoverShown = nil
            // Only beside the photo the folder showed, as any write.
            let file: FileFingerprint?
            switch state.mainFile {
            case .unchecked: file = nil
            case .file(let f): file = f
            case .unknown:
                state.inFlight = false
                state.blocked = .failed(.notTheSamePhoto)
                state.recheck = true
                state.slow = false
                photos[location] = state
                emit(location)
                return
            }
            photos[location] = state
            let outcome: Result<LeftoverRestore, any Error> = await BlockingIO.run(on: io) {
                Result {
                    guard let shown else { return .notAsShown(try SidecarWriter.leftover(at: target, using: fs)) }
                    return try SidecarWriter.restoreLeftover(at: target, shown: shown, using: fs, mainFile: file)
                }
            }
            state = photos[location]!
            switch outcome {
            case .success(.restored(let fields)):
                // What the sidecar holds now: the next write's base.
                state.baseline = fields
                state.mayHaveLanded = nil
                state.fromLeftover = SidecarIntent()
            case .success(.notAsShown(let temp?)):
                // Changed since it was shown (or a sidecar appeared): shown
                // again as it is now; nothing done.
                state.inFlight = false
                state.slow = false
                state.blocked = .leftover(temp)
                photos[location] = state
                emit(location)
                return
            case .success(.notAsShown(nil)):
                // Gone: nothing to restore. Any pending change is written
                // below, checked against the disk as always.
                break
            case .failure(let error):
                let writeError = error as? SidecarWriteError
                    ?? .io(FileSystemError(.rename, name: location.sidecarName, code: EIO))
                switch writeError {
                case .notConfirmed, .readBackMismatch:
                    // Renamed, then unconfirmed: finding it there later is
                    // our own restore, not another app's change.
                    state.mayHaveLanded = shown
                case .io(let e) where e.operation == .rename:
                    // The rename's reply was lost: it may have happened.
                    state.mayHaveLanded = shown
                case .notTheSamePhoto:
                    // Another photo under the name: only a reopen checks again.
                    state.recheck = true
                default:
                    break
                }
                state.inFlight = false
                state.slow = false
                state.blocked = .failed(writeError)
                photos[location] = state
                emit(location)
                return
            }
            if pending(location).isEmpty {
                state.inFlight = false
                state.slow = false
                photos[location] = state
                emit(location)
                forgetIfDone(location)
                return
            }
            photos[location] = state
            emit(location)
        } else if let action {
            // A leftover decision first, through the same serial path.
            // Read the leftover; for Apply, journal what it meant (under
            // anything newer) before the temp file goes; then remove it.
            let found: Result<LeftoverTemp?, any Error> = await BlockingIO.run(on: io) {
                Result { try SidecarWriter.leftover(at: target, using: fs) }
            }
            state = photos[location]!
            let shown = state.leftoverShown
            state.leftoverShown = nil
            if case .success(let temp?) = found, let shown,
               temp.intended != shown.intended || temp.isOnlyCopy != shown.isOnlyCopy {
                // Not the leftover the user decided on: shown again, and
                // nothing of it is applied or removed.
                state.inFlight = false
                state.slow = false
                state.blocked = .leftover(temp)
                photos[location] = state
                emit(location)
                return
            }
            var failure: SidecarWriteError?
            /// The fields only the leftover supplied (nothing newer was pending for them).
            var leftoverOnly = SidecarIntent()
            switch found {
            case .success(let temp):
                if action == .applyLeftover, let intended = temp?.intended {
                    let leftover = SidecarIntent(rating: .some(intended.rating), label: .some(intended.label))
                    // Less an earlier Apply's fields that couldn't be taken
                    // back out (`fromLeftover`): this leftover's values win.
                    let pending = Self.without(state.fromLeftover, from: self.pending(location))
                    if pending.rating == nil { leftoverOnly.rating = leftover.rating }
                    if pending.label == nil { leftoverOnly.label = leftover.label }
                    do {
                        try payConfirmsOwed()
                        try journal.record(leftover.merged(with: pending), at: location, photo: state.photo,
                                           baseline: state.baseline, now: now())
                        state.applying = leftoverOnly
                    } catch {
                        failure = .refused("the leftover's change couldn't be saved on this device")
                        // Nothing was added: if the temp file goes anyway,
                        // the Apply still didn't happen.
                        leftoverOnly = SidecarIntent()
                    }
                }
            case .failure(let error):
                failure = error as? SidecarWriteError ?? .io(FileSystemError(.read, name: location.tempName, code: EIO))
            }
            if failure == nil {
                photos[location] = state
                let removed: Result<Void, any Error> = await BlockingIO.run(on: io) {
                    Result { try SidecarWriter.discardLeftover(at: target, using: fs) }
                }
                state = photos[location]!
                // Less any field the user set meanwhile.
                leftoverOnly = state.applying
                if case .failure(let error) = removed {
                    failure = error as? SidecarWriteError ?? .io(FileSystemError(.remove, name: location.tempName, code: EIO))
                }
            }
            if failure != nil, action == .applyLeftover, !leftoverOnly.merged(with: state.fromLeftover).isEmpty {
                // Did the temp file go anyway? Then the Apply stands. If that
                // can't be checked (card gone), treat it as still there.
                let stillThere: Bool = await BlockingIO.run(on: io) {
                    do { return try SidecarWriter.leftover(at: target, using: fs) != nil } catch { return true }
                }
                state = photos[location]!
                leftoverOnly = state.applying
                if !stillThere { failure = nil }
            }
            // The temp file is gone: an Apply stands for good, nothing of
            // it (this one's or an earlier one's) is to be taken out later.
            if failure == nil, action == .applyLeftover { state.fromLeftover = SidecarIntent() }
            state.applying = SidecarIntent()
            if let failure {
                // Undo only what the Apply added (fields nothing newer has
                // changed since), in the journal: the choice is made
                // again later, and Discard must not write the leftover.
                let pending = self.pending(location)
                let undone = Self.without(leftoverOnly, from: pending)
                if undone != pending {
                    do {
                        try payConfirmsOwed()
                        try journal.set(undone, at: location, photo: state.photo, baseline: state.baseline, now: now())
                    } catch {
                        // The journal still holds the Apply: remember what a
                        // Discard takes out.
                        state.fromLeftover = state.fromLeftover.merged(with: leftoverOnly)
                    }
                }
                state.inFlight = false
                state.slow = false
                state.blocked = .failed(failure)
                photos[location] = state
                emit(location)
                return
            }
            if pending(location).isEmpty {
                state.inFlight = false
                state.slow = false
                photos[location] = state
                emit(location)
                forgetIfDone(location)
                return
            }
            photos[location] = state
            emit(location)
        }

        let intent = pending(location)
        let baseline = state.baseline
        var expected = baseline
        let landed = state.mayHaveLanded
        let time = now()
        let cutOff = state.createCutOff
        let file: FileFingerprint?
        switch state.mainFile {
        case .unchecked: file = nil
        case .file(let f): file = f
        case .unknown:
            // Can't check it's still the same photo: never written (fails closed).
            state.inFlight = false
            state.blocked = .failed(.notTheSamePhoto)
            state.recheck = true
            state.slow = false
            photos[location] = state
            emit(location)
            return
        }
        var result: Result<SidecarWriteResult, any Error> = await BlockingIO.run(on: io) {
            Result { try SidecarWriter.write(intent, expected: baseline, at: target, using: fs, now: time, mainFile: file,
                                             removeEmptyTemp: cutOff) }
        }
        // Our own earlier attempt landed after all: write again from there.
        var ownWriteLanded = false
        if case .success(.changedElsewhere(let onDisk)) = result, let landed, onDisk == landed {
            expected = landed
            ownWriteLanded = true
            let retryExpected = expected
            result = await BlockingIO.run(on: io) {
                Result { try SidecarWriter.write(intent, expected: retryExpected, at: target, using: fs, now: time, mainFile: file) }
            }
        }
        state = photos[location]!
        state.inFlight = false
        state.createCutOff = false
        switch result {
        case .success(.written(let fields, _)), .success(.unchanged(let fields)):
            state.slow = false
            state.baseline = fields
            state.attempts = 0
            state.retryAt = nil
            state.mayHaveLanded = nil
            // A verified write means no temp file was there: an earlier
            // Apply's fields are the photo's now, never taken out.
            state.fromLeftover = SidecarIntent()
            // After any confirms still owed for it: confirmed on its own, a
            // record they haven't settled yet would keep a field this
            // write's sidecar doesn't hold (another app changed it since),
            // and that field would be written again.
            confirmsOwed[location, default: []].append(fields)
            try? payConfirmsOwed()
        case .success(.changedElsewhere(let onDisk)):
            state.blocked = .changedElsewhere(onDisk: onDisk)
            state.attempts = 0
            state.retryAt = nil
            state.mayHaveLanded = nil
        case .success(.leftover(let temp)):
            state.blocked = .leftover(temp)
            state.attempts = 0
            state.retryAt = nil
        case .failure(let error):
            if ownWriteLanded {
                state.baseline = expected
                state.mayHaveLanded = nil
            }
            // Only a failure at or after the rename may have put our change on disk.
            switch error as? SidecarWriteError {
            case .notConfirmed?, .readBackMismatch?:
                state.mayHaveLanded = intent.applied(to: expected)
            case .io(let e)? where e.operation == .rename:
                state.mayHaveLanded = intent.applied(to: expected)
            default:
                break
            }
            let writeError = error as? SidecarWriteError ?? .io(FileSystemError(.write, name: location.sidecarName, code: EIO))
            // Only a create whose reply never came (timed out, connection
            // lost) may have made the temp file without saying so.
            if case .io(let e) = writeError, e.operation == .create, [ETIMEDOUT, ENOTCONN, ECONNRESET, EPIPE].contains(e.code) {
                state.createCutOff = true
            }
            // Another photo under the name: only a reopen of the folder checks it again.
            if writeError == .notTheSamePhoto { state.recheck = true }
            if current(location).folder != target.folder {
                // The folder was opened again at another path while this
                // ran (a reconnected share): tried there now, not counted.
                state.retryAt = nil
                state.recheck = false
                if !order.contains(location) { order.append(location) }
            } else if writeError.isRetryable, state.attempts < retryDelays.count {
                state.retryAt = clock.now + retryDelays[state.attempts]
                state.attempts += 1
            } else {
                state.blocked = .failed(writeError)
            }
        }
        // A failure, conflict or leftover is reported as that.
        if state.blocked != nil { state.slow = false }
        photos[location] = state
        emit(location)
        forgetIfDone(location)
    }

    /// Retries the journal's confirms of verified writes; throws at the
    /// first that still fails (the storage is failing: the rest stay owed).
    private func payConfirmsOwed() throws(PendingScoresJournal.Failure) {
        for location in Array(confirmsOwed.keys) {
            while let onDisk = confirmsOwed[location]?.first {
                try journal.confirm(location, onDisk: onDisk, now: now())
                confirmsOwed[location]?.removeFirst()
            }
            confirmsOwed[location] = nil
        }
    }

    /// Tests only: the confirms the journal owes (`confirmsOwed`).
    var owedConfirms: [SidecarLocation: [SidecarFields]] { confirmsOwed }

    /// `record` as the queue knows it: less what an owed confirm settled
    /// (nil: nothing left).
    private func lessOwed(_ record: PendingScore) -> PendingScore? {
        guard let owed = confirmsOwed[record.location] else { return record }
        var r = record
        for onDisk in owed {
            r.intent = r.intent.notYet(on: onDisk)
            r.baseline = onDisk
        }
        return r.intent.isEmpty ? nil : r
    }

    /// The write of run `run` is still going after `slowAfter`.
    private func markSlow(_ location: SidecarLocation, run: Int) {
        guard run == self.run, var state = photos[location], state.inFlight, !state.hanging else { return }
        state.slow = true
        state.hanging = true
        photos[location] = state
        emit(location)
    }

    /// `pending` without the fields `added` set (those still holding the
    /// value it set; a field changed since stays).
    static func without(_ added: SidecarIntent, from pending: SidecarIntent) -> SidecarIntent {
        var out = pending
        if let r = added.rating, out.rating == r { out.rating = nil }
        if let l = added.label, out.label == l { out.label = nil }
        return out
    }

    // MARK: Helpers

    private func status(_ location: SidecarLocation, _ s: PhotoState) -> Status {
        let pending = self.pending(location)
        let intended = pending.applied(to: s.baseline)
        if s.slow, s.blocked == nil { return .slow(intended: intended, running: s.inFlight && s.hanging) }
        switch s.blocked {
        case .failed(let e)?: return .failed(e, intended: intended)
        case .changedElsewhere(let onDisk)?: return .changedElsewhere(onDisk: onDisk, intended: intended)
        case .leftover(let temp)?: return .leftover(temp, intended: intended)
        case nil: return pending.isEmpty ? .written(s.baseline) : .pending(intended: intended)
        }
    }

    /// `location` at the path its folder was last opened at.
    private func current(_ location: SidecarLocation) -> SidecarLocation {
        guard let now = folderNow[location.folderKey], now != location.folder else { return location }
        return SidecarLocation(folder: now, volume: location.volume, sidecarName: location.sidecarName)
    }

    private func emit(_ location: SidecarLocation) {
        guard let state = photos[location] else { return }
        continuation.yield(Event(location: current(location), status: status(location, state),
                                 pending: pending(location), baseline: state.baseline))
    }

    /// Drops a settled photo from the work order (its baseline stays known
    /// until its folder is opened again: `forgetSettled`).
    private func forgetIfDone(_ location: SidecarLocation) {
        guard let s = photos[location], pending(location).isEmpty, s.blocked == nil, !s.inFlight, s.leftoverAction == nil else { return }
        order.removeAll { $0 == location }
    }

    /// Holds access to exactly the folders with work that can run.
    private func updateAccess() {
        // From the work order (photos with work: the only ones ever
        // written), not every photo known this session.
        let needed = Set(order.filter { location in
            guard let s = photos[location] else { return false }
            return s.inFlight || (s.blocked == nil && (!pending(location).isEmpty || s.leftoverAction != nil))
        }.map { current($0).folder })
        for folder in needed.subtracting(accessed) { host.beginAccess(to: folder) }
        for folder in accessed.subtracting(needed) { host.endAccess(to: folder) }
        accessed = needed
    }
}
