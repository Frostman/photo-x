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

    let folder: URL
    let photos: [IndexedPhoto]
    let filter: PhotoFilter
    /// What the shoot's photos are called on screen.
    let shown: ShootNames
    /// What of the card or folder the shoot doesn't show, so what isn't
    /// exported either, in words.
    let notIncluded: String?
    /// Folders whose photos the grid has folded away: exported all the same.
    let collapsed: Int
    /// How many folders the exported photos are in.
    var folders: Int { Set(photos.lazy.map(\.photo.folder)).count }
    /// Each photo's score as shown, by photo ID (Photos gets the stars).
    private(set) var scores: [String: Score]
    /// IDs of exported photos whose score changes aren't on disk yet,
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
        // Keep Both was said to the photos of the other choice.
        didSet { if kind != oldValue { waiting = nil; keepsBoth = false; nameThem(); rebuild() } }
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
    /// The largest file its format takes, when that's a limit (FAT32).
    private var targetLargest: Int64?
    /// The target's path inside its card, share or this device (read with the folder).
    private(set) var targetDetails: FolderDetails?
    /// What's in the target; nil while it's read (or before a target).
    private(set) var listing: Exporter.Listing?
    private(set) var scanning = false
    /// How far reading the target is; nil in its first second (most folders
    /// take less).
    private(set) var readingProgress: ReadingProgress?

    /// When it was first shown: for a second at least, so it doesn't flash.
    private var readingSince = 0.0

    struct ReadingProgress: Equatable {
        /// Files, of the target's.
        var done: Int
        /// 0: still being listed.
        var total: Int
        var secondsLeft: Double?
        var filesPerSecond: Double?
    }
    /// .xmp files compared so far, once that takes over a second.
    private(set) var comparedCount: (done: Int, total: Int)?
    private(set) var sameFolder = false
    private(set) var targetProblem: String?
    private(set) var check: TargetCheck?
    /// Whose the files under the photos' names in the target are.
    private var owners = TargetOwners()
    /// The shoot's photos that share a name with another one, exported or not.
    private let shared: SharedNames
    /// What the photos are called in the target.
    private(set) var naming = ExportNaming()
    /// Photos that share a name get their capture time added; off: they're
    /// left out. The user's choice on the page.
    var addsSuffixes = true {
        didSet { if addsSuffixes != oldValue { waiting = nil; nameThem(); rebuild() } }
    }
    /// The user chose to keep both where another photo has a name in this
    /// target: ours get a suffix. Asked for each target.
    private(set) var keepsBoth = false
    /// What putting ours over the .xmp there would change, for each one that
    /// differs of photos that are there already; nil while they're read.
    private(set) var changes: [SidecarChange]?
    /// Both sides' .xmp files are being read to compare them.
    var isComparing: Bool { destination == .folder && changes == nil && check?.sidecarPairs.isEmpty == false }
    /// Those read so far (by both files' size and date), and the reading.
    private var compared: [SidecarChange.Pair: SidecarChange] = [:]
    private var comparing: StopFlag?
    /// Set to drop the reading of the target under way.
    private var reading: StopFlag?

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

    /// The photos under the camera's names (what a target is read for).
    private let cameraItems: [ExportPlan.Item]
    /// By photo ID, as indexed.
    private let captureTimes: [String: CaptureTime]
    private let clipIDs: [String: String]
    /// How folders are read: as when a shoot opens, and as a saved server's
    /// settings say.
    struct Settings {
        /// Files at a time (the target, before and after the export).
        var inFlight: (URL) -> Int = { _ in Indexer.defaultInFlight }
        /// Bytes of a photo at a time.
        var chunk: (URL) -> Int = { _ in 4 << 20 }
    }

    private let settings: Settings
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
         shared: SharedNames = .none, shown: ShootNames = .plain, notIncluded: String? = nil, collapsed: Int = 0, settings: Settings = Settings(), read: any FileSystem, write: any ExportFileSystem,
         photosLibrary: any PhotosLibrary, photosAlbums: any PhotosAlbums, record: PhotosRecord) {
        self.folder = folder
        self.photos = photos
        self.filter = filter
        self.scores = scores
        self.unsaved = unsaved
        self.saving = saving
        self.shared = shared
        self.shown = shown
        self.notIncluded = notIncluded
        self.collapsed = collapsed
        self.settings = settings
        self.read = read
        self.write = write
        self.photosLibrary = photosLibrary
        self.photosAlbums = photosAlbums
        self.record = record
        captureTimes = Dictionary(photos.compactMap { p in p.metadata?.captureTime.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
        clipIDs = Dictionary(photos.compactMap { p in p.clip.flatMap { $0.idInFile ? $0.clipID : nil }.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
        cameraItems = ExportPlan(photos.map(\.photo), kind: .both, sidecars: [:], captureTimes: captureTimes, clipIDs: clipIDs, shown: shown).items
        let names = ExportNaming(cameraItems, shared: shared, owners: nil, suffixes: true, keepingBoth: false)
        let all = ExportPlan(photos.map(\.photo), kind: .both, sidecars: [:], captureTimes: captureTimes, clipIDs: clipIDs, names: names.names, shown: shown)
        naming = names
        plan = all
        everything = all
        photosPlan = PhotosPlan(photos.map { ($0.photo, $0.metadata?.captureTime, scores[$0.id] ?? $0.score) }, shown: shown)
        lookUpSidecars()
    }

    /// What the page calls the things it exports.
    var noun: ExportNoun { everything.clips == 0 ? .photo : everything.clips == photos.count ? .clip : .item }
    var hasClips: Bool { everything.clips > 0 }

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

    /// What the photos are called in the target: from what's there, for all
    /// of a photo's files, whatever the kind. Follows only the target and
    /// the user's choices, not the scores.
    private func nameThem() {
        naming = names(keepingBoth: keepsBoth)
    }

    private func names(keepingBoth: Bool) -> ExportNaming {
        ExportNaming(cameraItems, shared: shared, owners: listing == nil ? nil : owners, suffixes: addsSuffixes, keepingBoth: keepingBoth)
    }

    private func rebuild() {
        plan = ExportPlan(photos.map(\.photo), kind: kind, sidecars: sidecars ?? [:], captureTimes: captureTimes, clipIDs: clipIDs, names: naming.names, shown: shown)
        everything = ExportPlan(photos.map(\.photo), kind: .both, sidecars: sidecars ?? [:], captureTimes: captureTimes, clipIDs: clipIDs, names: naming.names, shown: shown)
        check = listing.map { TargetCheck(plan, listing: $0, owners: owners) }
        photosPlan = PhotosPlan(photos.map { ($0.photo, $0.metadata?.captureTime, scores[$0.id] ?? $0.score) }, shown: shown)
        compareSidecars()
    }

    /// Reads the .xmp files that differ, ours and the ones there (a few KB
    /// each, only those), to say which ratings change.
    private func compareSidecars() {
        comparing?.set(true)
        comparing = nil
        guard destination == .folder else { return changes = nil }
        let pairs = check?.sidecarPairs ?? [], new = pairs.filter { compared[$0] == nil }
        guard !new.isEmpty, let target else { return changes = pairs.compactMap { compared[$0] } }
        changes = nil
        comparedCount = nil
        let cancelled = StopFlag()
        comparing = cancelled
        let folder = folder, read = read, lanes = settings.inFlight(target)
        let started = ProcessInfo.processInfo.systemUptime, last = Mutex<Double>(0)
        let show = { @Sendable [weak self] (done: Int, total: Int) in
            _ = Task { @MainActor in if !cancelled.isSet { self?.comparedCount = (max(done, self?.comparedCount?.done ?? 0), total) } }
        }
        Task {
            let found = await SidecarChange.compare(new, from: folder, in: target, using: read, lanes: lanes, progress: { done, total in
                if ProcessInfo.processInfo.systemUptime - started >= 1, Self.due(false, last) { show(done, total) }
            }, shouldStop: { cancelled.isSet })
            // What was read is kept, also when a newer comparison took over
            // (scores can land one by one); one that couldn't be read is
            // tried again the next time.
            if target == self.target { compared.merge(found.filter { $0.value.kind != .unreadable }) { _, now in now } }
            guard !cancelled.isSet else { return }
            comparedCount = nil
            changes = pairs.compactMap { found[$0] ?? compared[$0] }
        }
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
        let places = photos.map { ($0.id, $0.photo.sidecarURL(in: folder)) }
        // Off Swift's cooperative pool (`BlockingIO`): a lookup stuck on a
        // dropped share holds one of its threads, not a pool thread.
        let look = { @Sendable () -> SidecarLookup in Self.lookUp(places, using: read, cancelled: { cancelled.isSet }) }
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

    /// Each photo's sidecar at its place, under the name asked for. A saved
    /// server's listing holds them all: nothing is asked for that isn't
    /// there (some servers drop the connection then). A name there only in
    /// another case is looked up as always: whether that's the same file is
    /// the server's to say.
    nonisolated static func lookUp(_ places: [(String, URL)], using read: any FileSystem, cancelled: () -> Bool) -> SidecarLookup {
        func key(_ folder: URL, _ name: String) -> String { folder.absoluteString + "\n" + name }
        var listed: [String: FileFingerprint] = [:], anyCase: Set<String> = []
        var fromListing = !places.isEmpty && places.allSatisfy { !$0.1.isFileURL }
        var found: [String: FileFingerprint] = [:]
        do throws(FileSystemError) {
            if fromListing {
                for folder in Set(places.map { $0.1.deletingLastPathComponent() }) {
                    // An empty one can't be right: the photos are in it.
                    guard let entries = try read.entries(in: folder), !entries.isEmpty else {
                        fromListing = false
                        break
                    }
                    for entry in entries where !entry.isFolder {
                        listed[key(folder, entry.fingerprint.name)] = entry.fingerprint
                        anyCase.insert(key(folder, entry.fingerprint.name.lowercased()))
                    }
                }
            }
        } catch {
            return .failed("Couldn’t look up the sidecars: \(String(cString: strerror(error.code))). Close Export and try again.")
        }
        for (id, url) in places {
            if cancelled() { return .cancelled }
            if fromListing {
                let folder = url.deletingLastPathComponent(), name = url.lastPathComponent
                if let sidecar = listed[key(folder, name)] {
                    found[id] = sidecar
                    continue
                }
                if !anyCase.contains(key(folder, name.lowercased())) { continue }
            }
            do throws(FileSystemError) {
                found[id] = try read.fingerprint(of: url)
            } catch where error.code == ENOENT {
                continue
            } catch {
                return .failed("Couldn’t look up \(url.lastPathComponent): \(String(cString: strerror(error.code))). Close Export and try again.")
            }
        }
        return .found(found)
    }

    enum SidecarLookup: Sendable, Equatable {
        case found([String: FileFingerprint])
        case failed(String)
        case cancelled
    }

    // MARK: Folder target

    /// The folder the user picked: its access is held while this page is
    /// open; then it's read (names, sizes and dates, and the capture times
    /// of images under the photos' names; nothing is written).
    func choose(_ url: URL) {
        guard !isRunning else { return }
        releaseTarget()
        waiting = nil
        if url.isFileURL, url.startAccessingSecurityScopedResource() { accessed = url }
        target = url
        targetLocation = SMBLocation(url).map { FolderLocation(kind: .networkShare, volumeName: $0.share) } ?? FolderLocation.of(url)
        targetDetails = nil
        compared = [:]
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
        readingProgress = nil
        owners = TargetOwners()
        keepsBoth = false
        nameThem()
        reading?.set(true)
        comparing?.set(true)
        changes = nil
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
        let cancelled = StopFlag()
        reading = cancelled
        let folder = folder, read = read, write = write, items = ExportNaming.candidates(cameraItems), lanes = settings.inFlight(target)
        let show = { @Sendable [weak self] (progress: ReadingProgress) in
            _ = Task { @MainActor in
                self?.show(progress, of: mine)
            }
        }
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
            let result = await BlockingIO.run { () -> (Bool, Result<Exporter.Reading, FileSystemError>, Int64?, Int64?) in
                let empty = Exporter.Reading(listing: .init(files: [], leftovers: []), owners: TargetOwners())
                if write.isFolder(target, in: folder) { return (true, .success(empty), nil, nil) }
                // Free space as the run reads it (the folder is only opened).
                let space = try? write.withExportFolder(target, from: folder) { (try $0.availableBytes(), $0.largestFile) }
                do throws(FileSystemError) {
                    return (false, .success(try Self.readTarget(target, for: items, using: read, lanes: lanes, show: show, cancelled: cancelled)), space?.0, space?.1)
                } catch {
                    return (false, .failure(error), space?.0, space?.1)
                }
            }
            guard mine == generation else { return }
            if readingProgress != nil {
                try? await Task.sleep(for: .seconds(max(0, readingSince + 1 - ProcessInfo.processInfo.systemUptime)))
                guard mine == generation else { return }
            }
            readingProgress = nil
            scanning = false
            sameFolder = result.0
            targetFree = result.2
            targetLargest = result.3
            switch result.1 {
            case .success(let reading):
                if !sameFolder {
                    listing = reading.listing
                    owners = reading.owners
                    nameThem()
                }
            case .failure(let error):
                targetProblem = "Couldn’t read \(target.lastPathComponent): \(String(cString: strerror(error.code)))."
            }
            rebuild()
        }
    }

    /// The reports come from other threads, so perhaps late or out of order.
    private func show(_ progress: ReadingProgress, of reading: Int) {
        guard reading == generation, scanning, progress.done >= readingProgress?.done ?? 0 else { return }
        if readingProgress == nil { readingSince = ProcessInfo.processInfo.systemUptime }
        readingProgress = progress
    }

    /// Reads the target, saying how far it is once that takes over a second:
    /// the same count and time left as when a shoot opens.
    nonisolated private static func readTarget(_ target: URL, for items: [ExportPlan.Item], using fs: any FileSystem, lanes: Int,
                                               show: @escaping @Sendable (ReadingProgress) -> Void, cancelled: StopFlag) throws(FileSystemError) -> Exporter.Reading {
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        let started = now()
        // The listing alone can take a while, and says nothing meanwhile.
        let listed = Mutex(false)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if !listed.withLock({ $0 }), !cancelled.isSet { show(ReadingProgress(done: 0, total: 0)) }
        }
        defer { listed.withLock { $0 = true } }
        var estimator: TimeLeftEstimator?
        return try Exporter.read(target, for: items, using: fs, lanes: lanes, progress: { done, total in
            listed.withLock { $0 = true }
            if estimator == nil { estimator = TimeLeftEstimator(total: total, start: now()) }
            let left = estimator?.record(done: done, at: now())
            guard now() - started >= 1 else { return }
            show(ReadingProgress(done: done, total: total, secondsLeft: left, filesPerSecond: done > 0 ? Double(done) / (now() - started) : nil))
        }, shouldStop: { cancelled.isSet })
    }

    /// Cancel while the target is read: back to choosing one.
    func cancelReading() {
        guard scanning else { return }
        generation += 1
        reading?.set(true)
        comparing?.set(true)
        releaseTarget()
        scanning = false
        readingProgress = nil
        target = nil
        targetLocation = nil
        targetDetails = nil
        targetFree = nil
        listing = nil
        changes = nil
        check = nil
        nameThem()
        rebuild()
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
            // Keep Both can still take those that can't be replaced.
            if filesToCopy(.replaceAll)?.isEmpty == true, check?.otherPhotos.contains(where: { naming.keepBoth[$0.id] != nil }) != true {
                if check?.conflicts.isEmpty == false { return "Nothing else to export here. Choose a new folder for the \(noun.many) that can’t go into this one." }
                if check?.sameNamed.isEmpty == false { return "Nothing else to export. \(noun.many.capitalized) that share a name can’t go into one folder." }
                return "Everything is there already."
            }
            if let most = targetLargest, let big = filesToCopy(.replaceAll)?.first(where: { $0.fingerprint.size > most }) {
                return "\(big.name) is \(Self.size(big.fingerprint.size)), and this drive’s format (FAT32) can’t hold files over \(Self.size(most)). Choose another folder."
            }
            if let short = bytesShort(.skip) {
                return "Not enough space: it needs \(Self.size(short.need)), and \(Self.size(short.free)) is free."
            }
            return nil
        }
    }

    /// Whether every file to export is in the target already, the same ones.
    /// Never before the sidecars were looked up (the plan has none then), and
    /// not while a score isn't on disk: the .xmp there may be older.
    var allThere: AllThere? {
        guard destination == .folder, !isDemo, run == .idle, sidecars != nil, sidecarProblem == nil, !scanning,
              let check, !plan.files.isEmpty, !check.asksTwice, check.identical.count == plan.files.count else { return nil }
        return saving || !unsaved.isEmpty ? .butUnsaved : .yes
    }

    enum AllThere { case yes, butUnsaved }

    /// Files an export with `choice` would copy: all but those already
    /// there and those it skips.
    func filesToCopy(_ choice: ConflictChoice) -> [ExportFile]? { check?.files(choice) }

    /// What an export with `choice` needs and what's free, when it doesn't
    /// fit. Counted as the run counts it: every file it writes, a replaced
    /// one in full (it's written beside the old one first).
    func bytesShort(_ choice: ConflictChoice) -> (need: Int64, free: Int64)? {
        guard let free = targetFree, let need = filesToCopy(choice)?.reduce(Int64(0), { $0 + $1.fingerprint.size }), need > free else { return nil }
        return (need, free)
    }

    /// The target as the confirm alerts show it, frozen when the first one
    /// opened: only the conflicts they showed are skipped or replaced.
    private(set) var confirming: TargetCheck?
    /// The rating changes they show; nil when they weren't read yet.
    private(set) var confirmingChanges: [SidecarChange]?
    /// Choices that don't fit (then the alert doesn't offer them).
    private(set) var tooBig: [ConflictChoice: (need: Int64, free: Int64)] = [:]
    /// The same for Keep Both.
    private(set) var keepBothShort: (need: Int64, free: Int64)?

    /// Photos with unsaved scores when the alert opened (it warned of them).
    private var confirmingUnsaved: Set<String> = []
    /// Bumped when a choice needs the alert again (scores couldn't be saved
    /// since it was shown, so it warns of them): the page shows it again.
    private(set) var reconfirm = 0

    /// Export needs a yes (`needsConfirmation`): freezes what the alert shows.
    func askToConfirm() {
        confirming = check
        confirmingChanges = changes
        tooBig = [:]
        for choice in ConflictChoice.allCases { tooBig[choice] = bytesShort(choice) }
        keepBothShort = nil
        if !keepsBoth, !naming.keepBoth.isEmpty, let listing, let free = targetFree {
            let both = ExportPlan(photos.map(\.photo), kind: kind, sidecars: sidecars ?? [:], captureTimes: captureTimes, clipIDs: clipIDs, names: names(keepingBoth: true).names)
            let need = TargetCheck(both, listing: listing, owners: owners).files(.skip).reduce(Int64(0)) { $0 + $1.fingerprint.size }
            if need > free { keepBothShort = (need, free) }
        }
        confirmingUnsaved = Set(unsaved)
        #if DEBUG
        if let lands = testScoreLands, let first = photos.first {
            testScoreLands = nil
            if lands == "conflict", let target, target.path.hasPrefix(FileManager.default.temporaryDirectory.path + "/") {
                // Not a score: another photo's file lands in the target.
                try? Data([1]).write(to: target.appending(path: "DSC00003.ARW"))
                return
            }
            scoresChanged(scores: scores, unsaved: lands == "unsaved" ? unsaved + [first.id] : unsaved, saving: lands == "saving")
        }
        #endif
    }

    /// Keep both, chosen in the first question: ours get a suffix. What's
    /// there isn't touched, so that's the only yes for them; other conflicts
    /// are asked about as always. True when nothing is left to ask.
    func keepBoth() -> Bool {
        guard confirming != nil, !locksPage else { return false }
        // What the question warned of: a score that couldn't be saved since
        // is still asked about (`start`).
        let warned = confirmingUnsaved
        keepsBoth = true
        nameThem()
        rebuild()
        askToConfirm()
        confirmingUnsaved = warned
        guard check?.asksTwice == true else { return true }
        reconfirm += 1   // the page shows it again, for the rest
        return false
    }

    /// Back to asking about photos whose name another one has there.
    func dontKeepBoth() {
        guard !locksPage else { return }
        keepsBoth = false
        nameThem()
        rebuild()
    }

    /// How many of the conflicts the first question shows can keep both.
    var canKeepBoth: Int {
        guard let confirming, !keepsBoth, keepBothShort == nil else { return 0 }
        return confirming.otherPhotos.count { naming.keepBoth[$0.id] != nil }
    }

    /// `unsaved` as shown.
    var unsavedNames: [String] {
        let ids = Set(unsaved)
        return photos.filter { ids.contains($0.id) }.map { shown.name($0.photo) }
    }

    /// Exported photos that share a name with another one of the shoot and
    /// can be told apart by their capture time.
    var sharingNames: Int { cameraItems.count { shared.names[$0.id] != nil } }

    /// Photos that get another name here, "100/DSC00012 → DSC00012-091540",
    /// for `ids` in the page's order.
    func renamed(_ ids: some Collection<String>) -> [String] {
        let ids = Set(ids)
        return everything.items.filter { ids.contains($0.id) }.map { "\($0.place) → \($0.target)" }
    }

    #if DEBUG
    /// UI tests (`-PhotoXExportScoreLands`): a score change (or another
    /// photo's file) lands once, as the confirm alert opens.
    var testScoreLands: String?
    /// The confirm alert is asked to show, and how many times it was
    /// (for the test snapshot).
    var testAlertUp = false
    var testAlertsShown = 0
    /// The second question, while it's up (its words).
    var testSecondQuestion: String?
    #endif

    /// Export needs a yes first: the folder has files, photos are left
    /// out, or scores aren't saved.
    var needsConfirmation: Bool {
        switch destination {
        case .folder: !(check?.isEmpty ?? true) || check?.asksTwice == true || !unsaved.isEmpty
        // Photos gets the scores as shown, saved or not.
        case .photos: false
        }
    }

    /// A choice tapped in the confirm alert while a score change was being
    /// saved or the sidecars looked up again: it starts once they're done,
    /// unless the page changed meanwhile (where, what, the folder, closing,
    /// or Cancel drop it).
    private(set) var waiting: ConflictChoice?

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

    /// `choice`, for the conflicts the confirm alerts showed. One they
    /// didn't leaves its photo alone, for the user to review.
    func start(_ choice: ConflictChoice) {
        guard !isRunning, !closed else { return }
        if blocked != nil, briefly {
            waiting = choice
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
        case .folder: startCopy(choice)
        case .photos: startAdding()
        }
    }

    private func startCopy(_ choice: ConflictChoice) {
        guard let target, let check else { return }
        stop.set(false)
        let plan = plan, folder = folder, read = read, write = write, stop = stop
        let confirmed = confirming?.conflicts ?? []
        begin(.copying(Exporter.Progress()))
        let finished = finished
        let last = Mutex<Double>(0)
        let show = { @Sendable [weak self] (p: Exporter.Progress) in
            _ = Task { @MainActor in self?.progressed(.copying(p)) }
        }
        let chunk = settings.chunk(folder), lanes = settings.inFlight(target)
        let begun = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        let fault = testCheckFault
        #endif
        // When the page first said "Checking".
        let said = Mutex<Double?>(nil)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                defer { finished.signal() }
                var outcome = await BlockingIO.run {
                    Exporter.run(plan, from: folder, to: target, check: check, confirmed: confirmed, choice: choice,
                                 read: read, write: write, chunk: chunk, lanes: lanes,
                                 progress: { p in
                                     // The look at the folder first: said once
                                     // it takes over a second.
                                     let looking = p.phase == .looking
                                     if looking, ProcessInfo.processInfo.systemUptime - begun < 1 { return }
                                     guard Self.due(!looking && (p.current == nil || p.bytesDone == 0), last) else { return }
                                     show(p)
                                 },
                                 shouldStop: { stop.isSet })
                }
                guard outcome.failure == nil, !outcome.stopped, !outcome.expected.isEmpty else { return outcome }
                #if DEBUG
                Self.apply(fault, to: target)
                #endif
                // Read again and compared with what should be there. Said on
                // the page only once it takes over a second.
                let total = outcome.expected.count, started = ProcessInfo.processInfo.systemUptime
                outcome.check = await ExportCheck.run(outcome.expected, in: target, using: read, lanes: lanes, progress: { done in
                    guard ProcessInfo.processInfo.systemUptime - started >= 1, Self.due(false, last) else { return }
                    var p = Exporter.Progress(filesDone: done, filesTotal: total)
                    p.phase = .checking
                    said.withLock { $0 = $0 ?? ProcessInfo.processInfo.systemUptime }
                    show(p)
                }, shouldStop: { stop.isSet })
                return outcome
            }.value
            // Said for a second at least, so it doesn't flash.
            if let since = said.withLock({ $0 }), !stop.isSet {
                try? await Task.sleep(for: .seconds(max(0, since + 1 - ProcessInfo.processInfo.systemUptime)))
            }
            end(.copied(outcome))
        }
    }

    #if DEBUG
    /// UI tests (`-PhotoXExportCheck`): what goes wrong in the target (the
    /// tests' own, in the temp directory) between the copy and the check.
    var testCheckFault: String?

    nonisolated private static func apply(_ fault: String?, to target: URL) {
        guard let fault, target.path.hasPrefix(FileManager.default.temporaryDirectory.path + "/") else { return }
        try? FileManager.default.removeItem(at: fault == "missing" ? target.appending(path: "DSC00004.HIF") : target)
    }
    #endif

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
        // Each comes in a task of its own: a late one never goes back.
        if case .copying(let new) = state, case .copying(let old) = run, (new.phase, new.filesDone) < (old.phase, old.filesDone) { return }
        run = state
    }

    /// Back from the result to the page, the target read again: for photos
    /// left alone because of a conflict that turned up meanwhile. Nothing
    /// starts by itself. The caller brings the scores up to date.
    func review() {
        guard isDone, case .copied = run, !closed else { return }
        run = .idle
        startedAt = nil
        rescan()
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
        reading?.set(true)
        comparing?.set(true)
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

/// "photo", "clip", or "item" when there are both.
enum ExportNoun {
    case photo, clip, item

    var one: String {
        switch self {
        case .photo: "photo"
        case .clip: "video"
        case .item: "item"
        }
    }
    var many: String { one + "s" }
    /// "1 photo", "1,204 photos".
    func count(_ n: Int) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }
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
