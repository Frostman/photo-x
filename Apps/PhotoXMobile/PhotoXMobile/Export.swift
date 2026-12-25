import Foundation
import Observation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Synchronization
import UIKit

/// The Export page's state: the photos the grid showed when it opened,
/// what to export, where to (a folder or Photos) and the run itself.
/// Reads the shoot's folder (sidecars are looked up on disk, again as
/// score changes land: the index can be older); writes only into the
/// target folder through `Exporter`, or into Photos through
/// `PhotosExporter`.
@MainActor @Observable
final class ExportModel {
    /// What other windows use (the window's `WindowModel`): an export
    /// target is used by one export at a time and never a folder open in
    /// any window, and Photos takes one export at a time.
    weak var claims: (any ExportClaims)?
    /// This page holds its target's claim.
    private var targetClaimed = false
    /// Exports running in all windows (the screen stays on while any runs).
    private static var running = 0
    /// The pages exporting now, so background time running out stops all
    /// of them at once.
    private static var exporting: [WeakExport] = []
    /// When the time iOS gave the app runs out: one 2 s budget shared by
    /// every window's export (each waiting its own 2 s on the main thread
    /// could hold it 4 s or more while iOS suspends the app).
    private static var stopDeadline: DispatchTime?
    private struct WeakExport { weak var model: ExportModel? }

    enum Destination: Hashable {
        case folder, photos
    }

    enum Run: Equatable {
        case idle
        case copying(Exporter.Progress)
        case copied(Exporter.Outcome)
        case adding(PhotosExporter.Progress)
        case added(PhotosExporter.Outcome)
    }

    /// What to do with files whose name is taken by a different file.
    enum Differing {
        case replace, keep
    }

    let folder: URL
    let photos: [IndexedPhoto]
    let filter: PhotoFilter
    /// Each photo's score as shown, by photo ID (Photos gets the stars).
    private(set) var scores: [String: Score]
    /// Stems of exported photos whose score changes aren't on disk yet,
    /// and whether any of those is still being saved (not failed).
    private(set) var unsaved: [String]
    private(set) var saving: Bool
    /// A write the app is waiting on runs too long: a card, drive or share
    /// isn't answering (`saving` then waits on it).
    var writesStalled = false

    var destination = Destination.folder {
        didSet { if destination != oldValue { waiting = nil; rebuild() } }
    }

    var kind = ExportKind.both {
        didSet { if kind != oldValue { waiting = nil; rebuild() } }
    }

    /// Each photo's sidecar on disk, by photo ID; nil while being looked up.
    private(set) var sidecars: [String: FileFingerprint]?
    /// A sidecar that couldn't be looked up (not just missing).
    private(set) var sidecarProblem: String?
    private(set) var plan: ExportPlan
    /// Every file of the photos, whatever the kind (the page's table shows
    /// the kinds not picked too, greyed out).
    private(set) var everything: ExportPlan

    // Folder target.
    private(set) var target: URL?
    private(set) var targetLocation: FolderLocation?
    private(set) var targetFree: Int64?
    /// The target's path inside its card, share or this device (read with the folder).
    private(set) var targetDetails: FolderDetails?
    /// What's in the target; nil while it's read (or before a target).
    private(set) var listing: Exporter.Listing?
    private(set) var scanning = false
    private(set) var sameFolder = false
    private(set) var targetProblem: String?
    private(set) var check: TargetCheck?

    // Photos target.
    private(set) var photosPlan: PhotosPlan
    /// The album (nil: the library only).
    private(set) var album: PhotosAlbum?
    /// Keys of photos already in the album; nil while it's checked.
    private(set) var inAlbum: Set<String>? = []
    let photosLibrary: any PhotosLibrary
    let photosAlbums: any PhotosAlbums
    let record: PhotosRecord

    private(set) var run = Run.idle
    private(set) var startedAt: Double?

    private let read: any FileSystem
    private let write: any ExportFileSystem
    private let stop = StopFlag()
    /// Bumped with every target; older reads of a target are dropped.
    private var generation = 0
    private var lookups = 0
    /// Set to drop the lookup under way (a newer one replaces it).
    private var lookup: StopFlag?
    /// The target whose security-scoped access this page holds.
    private var accessed: URL?
    private var background = UIBackgroundTaskIdentifier.invalid
    /// Signalled by the run when it has finished (and cleaned up), from its
    /// own thread: the background-time handler waits for it.
    private var finished = DispatchSemaphore(value: 0)

    init(folder: URL, photos: [IndexedPhoto], filter: PhotoFilter, scores: [String: Score], unsaved: [String], saving: Bool,
         read: any FileSystem, write: any ExportFileSystem,
         photosLibrary: any PhotosLibrary, photosAlbums: any PhotosAlbums, record: PhotosRecord) {
        self.folder = folder
        self.photos = photos
        self.filter = filter
        self.scores = scores
        self.unsaved = unsaved
        self.saving = saving
        self.read = read
        self.write = write
        self.photosLibrary = photosLibrary
        self.photosAlbums = photosAlbums
        self.record = record
        let all = ExportPlan(photos.map(\.photo), kind: .both, sidecars: [:])
        plan = all
        everything = all
        photosPlan = PhotosPlan(photos.map { ($0.photo, $0.metadata?.captureTime, scores[$0.id] ?? $0.score) })
        lookUpSidecars()
    }

    var isRunning: Bool {
        switch run {
        case .copying, .adding: true
        default: false
        }
    }

    var isDone: Bool {
        switch run {
        case .copied, .added: true
        default: false
        }
    }

    private func rebuild() {
        plan = ExportPlan(photos.map(\.photo), kind: kind, sidecars: sidecars ?? [:])
        everything = ExportPlan(photos.map(\.photo), kind: .both, sidecars: sidecars ?? [:])
        check = listing.map { TargetCheck(planned: plan.files, existing: $0.files) }
        photosPlan = PhotosPlan(photos.map { ($0.photo, $0.metadata?.captureTime, scores[$0.id] ?? $0.score) })
    }

    /// Score changes landed (or failed) while the page is open: the shown
    /// scores, the unsaved list and the sidecars on disk follow.
    /// `sidecarWritten`: the sidecars on disk may have changed (a write
    /// landed, failed after its rename, or another app changed one); a
    /// pending or slow change alone leaves them as they are, and on a share
    /// each lookup is a round trip per photo.
    func scoresChanged(scores: [String: Score], unsaved: [String], saving: Bool, sidecarWritten: Bool = true) {
        guard !isRunning, !isDone else { return }
        self.scores = scores
        self.unsaved = unsaved
        self.saving = saving
        guard sidecarWritten else {
            rebuild()
            return
        }
        // Export waits for the fresh lookup: a sidecar just written must go.
        sidecars = nil
        lookUpSidecars()
    }

    /// One attribute lookup per photo, in the shoot's folder (read only).
    /// Only a missing file means "no sidecar"; any other error stops the
    /// export with a message (its .xmp would be left out).
    private func lookUpSidecars() {
        lookups += 1
        let mine = lookups
        lookup?.set(true)
        let cancelled = StopFlag()
        lookup = cancelled
        let folder = folder, read = read
        let names = photos.map { ($0.id, $0.photo.sidecarName) }
        // Off Swift's cooperative pool (`BlockingIO`): a lookup stuck on a
        // dropped share holds one of its threads, not a pool thread.
        let look = { @Sendable () -> SidecarLookup in
            var found: [String: FileFingerprint] = [:]
            for (id, name) in names {
                if cancelled.isSet { return .cancelled }
                do throws(FileSystemError) {
                    found[id] = try read.fingerprint(of: folder.appending(path: name, directoryHint: .notDirectory))
                } catch where error.code == ENOENT {
                    continue
                } catch {
                    return .failed("Couldn’t look up \(name): \(String(cString: strerror(error.code))). Close Export and try again.")
                }
            }
            return .found(found)
        }
        Task {
            let result = await BlockingIO.run(look)
            guard mine == lookups else { return }
            switch result {
            case .found(let found):
                sidecarProblem = nil
                sidecars = found
                rebuild()
                if let choice = waiting {
                    if blocked == nil {
                        waiting = nil
                        start(choice)
                    } else if !briefly {
                        waiting = nil
                    }
                }
            case .failed(let problem):
                sidecarProblem = problem
                waiting = nil
            case .cancelled:
                break
            }
        }
    }

    enum SidecarLookup: Sendable {
        case found([String: FileFingerprint])
        case failed(String)
        case cancelled
    }

    // MARK: Folder target

    /// The folder the user picked: its access is held while this page is
    /// open; then it's read (names, sizes and dates; nothing is written).
    func choose(_ url: URL) {
        guard !isRunning else { return }
        releaseTarget()
        waiting = nil
        if url.isFileURL, url.startAccessingSecurityScopedResource() { accessed = url }
        target = url
        targetLocation = SMBLocation(url).map { FolderLocation(kind: .networkShare, volumeName: $0.share) } ?? FolderLocation.of(url)
        targetDetails = nil
        rescan()
    }

    func rescan() {
        guard let target else { return }
        waiting = nil
        // The alert showed the folder as it was: it's read again first.
        confirming = nil
        generation += 1
        let mine = generation
        // Where it is: read only, so even a target refused below shows it,
        // read beside the listing rather than before it.
        Task {
            let details = await FolderDetailsReader.read(target, lane: .target)
            if mine == generation { targetDetails = details }
        }
        listing = nil
        check = nil
        targetProblem = nil
        sameFolder = false
        if !targetClaimed, let claims {
            if let reason = claims.claimExportTarget(target) {
                scanning = false
                targetFree = nil
                targetProblem = reason
                rebuild()
                return
            }
            targetClaimed = true
        }
        scanning = true
        let folder = folder, read = read, write = write
        Task {
            // The same folder by another path, in use by another window.
            if let reason = await claims?.exportTargetInUse(target) {
                guard mine == generation else { return }
                // Not this page's to hold: an earlier claim has the folder.
                claims?.releaseExportTarget()
                targetClaimed = false
                scanning = false
                targetFree = nil
                targetProblem = reason
                rebuild()
                return
            }
            guard mine == generation else { return }
            let result = await BlockingIO.run { () -> (Bool, Result<Exporter.Listing, FileSystemError>, Int64?) in
                if write.isSameFolder(target, as: folder) { return (true, .success(.init(files: [], leftovers: [])), nil) }
                // Free space as the run reads it (the folder is only opened).
                let free = try? write.withExportFolder(target, from: folder) { try $0.availableBytes() }
                do throws(FileSystemError) {
                    return (false, .success(try Exporter.list(target, using: read)), free)
                } catch {
                    return (false, .failure(error), free)
                }
            }
            guard mine == generation else { return }
            scanning = false
            sameFolder = result.0
            targetFree = result.2
            switch result.1 {
            case .success(let listing):
                if !sameFolder { self.listing = listing }
            case .failure(let error):
                targetProblem = "Couldn’t read \(target.lastPathComponent): \(String(cString: strerror(error.code)))."
            }
            rebuild()
        }
    }

    private func releaseTarget() {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
        if targetClaimed { claims?.releaseExportTarget() }
        targetClaimed = false
    }

    // MARK: Photos target

    /// Library only (nil) or an album; an album is checked for photos
    /// already in it.
    func chooseAlbum(_ album: PhotosAlbum?) {
        guard !isRunning else { return }
        waiting = nil
        self.album = album
        guard let album else {
            inAlbum = []
            return
        }
        inAlbum = nil
        let items = photosPlan.items, albums = photosAlbums
        Task {
            let found = await albums.alreadyIn(album.id, items)
            guard self.album?.id == album.id else { return }
            inAlbum = found
        }
    }

    /// Photos handed to Photos while PhotoX was stopped: maybe there.
    var maybeInPhotos: [PhotosItem] {
        photosPlan.items.filter { record.state($0.key) == .maybe }
    }

    /// Add the photos PhotoX sent before again (the user deleted them in
    /// Photos since). Those found in the album are still skipped.
    var addAgain = false

    /// Photos PhotoX sent before, and not found in the album.
    var sentBefore: [PhotosItem] {
        let there = inAlbum ?? []
        return photosPlan.items.filter { record.contains($0.key) && !there.contains($0.key) }
    }

    /// Photos skipped: in the album, or (unless `addAgain`) sent before.
    var alreadyInPhotos: [PhotosItem] {
        let there = inAlbum ?? []
        return photosPlan.items.filter { there.contains($0.key) || (!addAgain && record.contains($0.key)) }
    }

    /// The photos Photos would get now.
    var photosToAdd: Int { photosPlan.items.count - alreadyInPhotos.count }

    // MARK: Export

    /// Why Export can't start now, or nil.
    /// The demo shoot: the page shows what Export does, and stops there
    /// (D6), so made-up "Sony" files never land in a real folder or Photos.
    var isDemo = false

    static let notAnswering = "A card, drive or share isn’t answering, so score changes aren’t saved yet. Export waits until they are."

    var blocked: String? {
        if isDemo { return "This is where the demo stops. With your own photos, Export copies them here." }
        if saving { return writesStalled ? Self.notAnswering : "Saving score changes first…" }
        switch destination {
        case .photos:
            if claims?.photosBusyElsewhere == true { return "Another window is adding photos to Photos. Export when it’s done." }
            if let problem = record.problem { return problem }
            if photosPlan.items.isEmpty { return "None of these photos has a HIF/JPG." }
            if album != nil, inAlbum == nil { return "Checking the album…" }
            if photosToAdd == 0 { return "They’re all in Photos already." }
            return nil
        case .folder:
            if let sidecarProblem { return sidecarProblem }
            if sidecars == nil { return "Looking up the sidecars…" }
            if plan.files.isEmpty { return "Nothing to export." }
            guard target != nil else { return "Choose a folder first." }
            if scanning { return "Reading the folder first." }
            if sameFolder || targetProblem != nil { return "Choose another folder." }
            if filesToCopy(.replace)?.isEmpty == true { return "Everything is there already." }
            if let short = bytesShort(.keep) {
                return "Not enough space: it needs \(Self.size(short.need)), and \(Self.size(short.free)) is free."
            }
            return nil
        }
    }

    /// Files an export would copy: all but those already there (and with
    /// `.keep`, but the differing ones).
    func filesToCopy(_ differing: Differing) -> [PhotoFile]? {
        guard let check else { return nil }
        let skip = check.identicalNames.union(differing == .keep ? check.differingNames : [])
        return plan.files.filter { !skip.contains($0.name.lowercased()) }
    }

    func bytesToCopy(_ differing: Differing) -> Int64? {
        filesToCopy(differing).map { $0.reduce(0) { $0 + $1.fingerprint.size } }
    }

    /// What an export with `differing` needs and what's free, when it
    /// doesn't fit. Counted as the run counts it: every file it writes, a
    /// replaced one in full (it's written beside the old one first).
    func bytesShort(_ differing: Differing) -> (need: Int64, free: Int64)? {
        guard let free = targetFree, let need = bytesToCopy(differing), need > free else { return nil }
        return (need, free)
    }

    /// The target as the confirm alert shows it, frozen when it opened:
    /// Replace goes over only the differing files it showed.
    private(set) var confirming: TargetCheck?
    /// Replacing them doesn't fit (then the alert doesn't offer it).
    private(set) var replaceShort: (need: Int64, free: Int64)?

    /// Stems with unsaved scores when the alert opened (it warned of them).
    private var confirmingUnsaved: Set<String> = []
    /// Bumped when a choice needs the alert again (scores couldn't be saved
    /// since it was shown, so it warns of them): the page shows it again.
    private(set) var reconfirm = 0

    /// Export needs a yes (`needsConfirmation`): freezes what the alert shows.
    func askToConfirm() {
        confirming = check
        replaceShort = bytesShort(.replace)
        confirmingUnsaved = Set(unsaved)
        #if DEBUG
        if let lands = testScoreLands, let first = photos.first {
            testScoreLands = nil
            scoresChanged(scores: scores, unsaved: lands == "unsaved" ? unsaved + [first.photo.stem] : unsaved, saving: lands == "saving")
        }
        #endif
    }

    #if DEBUG
    /// UI tests (`-PhotoXExportScoreLands`): a score change lands once, as
    /// the confirm alert opens.
    var testScoreLands: String?
    /// The confirm alert is asked to show, and how many times it was
    /// (for the test snapshot).
    var testAlertUp = false
    var testAlertsShown = 0
    #endif

    /// Export needs a yes first: the folder has files, or scores aren't saved.
    var needsConfirmation: Bool {
        switch destination {
        case .folder: !(check?.isEmpty ?? true) || !unsaved.isEmpty
        // Photos gets the scores as shown, saved or not.
        case .photos: false
        }
    }

    /// A choice tapped in the confirm alert while a score change was being
    /// saved or the sidecars looked up again: it starts once they're done,
    /// unless the page changed meanwhile (where, what, the folder, closing,
    /// or Cancel drop it).
    private(set) var waiting: Differing?

    /// Cancel on the page while a choice waits.
    func cancelWaiting() {
        waiting = nil
    }

    /// The last `reconfirm` the page took, and the last one leaving the
    /// app dropped.
    private var reconfirmTaken = 0
    private var reconfirmDropped = 0

    /// The user left the app: a waiting choice and an alert still to be
    /// shown again are dropped.
    func leftApp() {
        waiting = nil
        reconfirmDropped = reconfirm
    }

    /// The ask to show the alert again, taken once (nil: none new).
    func takeReask() -> Int? {
        guard reconfirm > reconfirmTaken else { return nil }
        reconfirmTaken = reconfirm
        return reconfirm
    }

    /// Whether ask `ask` is still to be shown: the newest, not dropped by
    /// leaving the app, on an open, unlocked page that still needs a yes.
    func stillAsks(_ ask: Int) -> Bool {
        ask == reconfirm && ask > reconfirmDropped && !closed && !locksPage && needsConfirmation
    }

    /// The page takes no changes: exporting, done, or a choice waits
    /// (only its Cancel, and Close, which drops it, work then).
    var locksPage: Bool { run != .idle || waiting != nil }

    /// Export into a folder waits only for a save or a sidecar lookup.
    private var briefly: Bool {
        destination == .folder && !isDemo && (saving || (sidecars == nil && sidecarProblem == nil))
    }

    /// `.replace`: the differing files the confirm alert showed go over
    /// the ones there; any other differing file is kept.
    func start(_ differing: Differing) {
        guard !isRunning, !closed else { return }
        if blocked != nil, briefly {
            waiting = differing
            return
        }
        guard blocked == nil else { return }
        // Scores that couldn't be saved since the alert was shown: it asks
        // again, with its warning, instead of starting.
        if destination == .folder, !Set(unsaved).isSubset(of: confirmingUnsaved) {
            reconfirm += 1
            return
        }
        switch destination {
        case .folder: startCopy(differing)
        case .photos: startAdding()
        }
    }

    private func startCopy(_ differing: Differing) {
        guard let target, let check else { return }
        stop.set(false)
        let files = plan.files, folder = folder, read = read, write = write, stop = stop
        let identical = check.identicalNames
        // A file that came to differ after the alert opened is kept.
        let replace = differing == .replace ? check.differingNames.intersection(confirming?.differingNames ?? []) : []
        let keep = check.differingNames.subtracting(replace)
        begin(.copying(Exporter.Progress()))
        let finished = finished
        let last = Mutex<Double>(0)
        Task {
            let outcome = await BlockingIO.run {
                defer { finished.signal() }
                return Exporter.run(files, from: folder, to: target, identical: identical, keep: keep, replace: replace,
                                    read: read, write: write,
                                    progress: { [weak self] p in
                                        guard Self.due(p.current == nil || p.bytesDone == 0, last) else { return }
                                        Task { @MainActor in self?.progressed(.copying(p)) }
                                    },
                                    shouldStop: { stop.isSet })
            }
            end(.copied(outcome))
        }
    }

    private func startAdding() {
        guard claims?.beginAddingToPhotos() ?? true else { return }
        stop.set(false)
        let items = photosPlan.items, folder = folder, read = read, stop = stop
        let skip = inAlbum ?? [], addAgain = addAgain, album = album, library = photosLibrary, albums = photosAlbums
        let record = record
        begin(.adding(PhotosExporter.Progress()))
        let finished = finished
        let last = Mutex<Double>(0)
        Task {
            // Asked here, on Export: add-only for the library; an album's
            // full access was asked when it was chosen.
            guard await albums.requestAccess(full: album != nil) else {
                var outcome = PhotosExporter.Outcome()
                outcome.failure = album == nil
                    ? "PhotoX isn’t allowed to add photos to Photos. Allow it in Settings → Apps → PhotoX → Photos."
                    : "Adding to an album needs full access to Photos. Allow it in Settings → Apps → PhotoX → Photos, or choose Library only."
                finished.signal()
                end(.added(outcome))
                return
            }
            if let album { RecentAlbums.use(album.id) }
            let outcome = await Task.detached(priority: .userInitiated) {
                defer { finished.signal() }
                return await PhotosExporter.run(items, from: folder, album: album?.id, skip: skip, addAgain: addAgain,
                                                record: record,
                                                library: library, read: read,
                                                progress: { [weak self] p in
                                                    guard Self.due(p.current == nil || p.done == 0, last) else { return }
                                                    Task { @MainActor in self?.progressed(.adding(p)) }
                                                },
                                                shouldStop: { stop.isSet })
            }.value
            end(.added(outcome))
        }
    }

    /// At most ~10 progress updates a second, plus the first and last.
    nonisolated private static func due(_ always: Bool, _ last: borrowing Mutex<Double>) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return last.withLock { l -> Bool in
            guard always || now - l >= 0.1 else { return false }
            l = now
            return true
        }
    }

    private func begin(_ state: Run) {
        finished = DispatchSemaphore(value: 0)
        startedAt = ProcessInfo.processInfo.systemUptime
        run = state
        keepRunning(true)
    }

    private func end(_ state: Run) {
        run = state
        keepRunning(false)
        if case .added = state { claims?.endAddingToPhotos() }
    }

    private func progressed(_ state: Run) {
        guard isRunning else { return }
        run = state
    }

    /// Stops after the file in hand (which is removed, not left half-done).
    func requestStop() {
        stop.set(true)
    }

    /// The page closes: the target's access goes, and a sidecar lookup
    /// under way stops.
    func close() {
        guard !isRunning else { return }
        closed = true
        generation += 1
        // A lookup under way stops, and its answer is dropped.
        lookups += 1
        lookup?.set(true)
        waiting = nil
        releaseTarget()
    }

    /// The page closed: it never starts (its folder's access and claim
    /// are given up).
    private(set) var closed = false

    /// While exporting the screen stays on; leaving the app asks iOS for
    /// time to finish the file in hand. When that time is up the run stops,
    /// and the time is given back once it has (at most 2 s later).
    private func keepRunning(_ on: Bool) {
        // Counted across windows: one export ending doesn't let the screen
        // sleep while another still runs.
        Self.running += on ? 1 : -1
        // A new export, or none left: the next expiry gets its own budget.
        if on || Self.running == 0 { Self.stopDeadline = nil }
        KeepAwake.set(ObjectIdentifier(ExportModel.self), Self.running > 0)
        Self.exporting.removeAll { $0.model == nil || $0.model === self }
        if on { Self.exporting.append(WeakExport(model: self)) }
        if on {
            let finished = finished
            background = UIApplication.shared.beginBackgroundTask(withName: "Export") { [weak self] in
                MainActor.assumeIsolated {
                    // Every window's export is asked first, then this one waits.
                    for export in Self.exporting { export.model?.requestStop() }
                    let deadline = Self.stopDeadline ?? .now() + 2
                    Self.stopDeadline = deadline
                    _ = finished.wait(timeout: deadline)
                    finished.signal()
                    self?.endBackground()
                }
            }
        } else {
            endBackground()
        }
    }

    private func endBackground() {
        if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        background = .invalid
    }

    /// Seconds left at the rate so far, once there's a rate.
    func secondsLeft(done: Double, total: Double) -> Double? {
        guard let startedAt, done > 0 else { return nil }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        guard elapsed >= 2 else { return nil }
        return (total - done) / (done / elapsed)
    }

    /// "6.9 GB", "0 KB".
    static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    /// Where PhotoX notes what it added to Photos.
    nonisolated static var recordURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoX/photos-exports.log")
    }
}

/// Stop, asked for on the main thread and read by the run.
final class StopFlag: Sendable {
    private let flag = Mutex(false)
    func set(_ on: Bool) { flag.withLock { $0 = on } }
    var isSet: Bool { flag.withLock { $0 } }
}

/// What an Export page needs from the other windows (see `ExportModel.claims`).
@MainActor
protocol ExportClaims: AnyObject {
    /// Claims `target` for this page's export; why it can't be used, or nil.
    func claimExportTarget(_ target: URL) -> String?
    /// Why `target` is in use as the same folder by another path, or nil.
    func exportTargetInUse(_ target: URL) async -> String?
    func releaseExportTarget()
    /// Another window is adding photos to Photos.
    var photosBusyElsewhere: Bool { get }
    /// Takes Photos for this export; false when another window has it.
    func beginAddingToPhotos() -> Bool
    func endAddingToPhotos()
}
