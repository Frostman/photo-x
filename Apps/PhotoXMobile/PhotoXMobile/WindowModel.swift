import Foundation
import Observation
import PhotoXDemo
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXLabs
import PhotoXModel
import PhotoXSidecar
import SwiftUI
import UIKit
import Synchronization

/// One window's state: which screen shows, the folder being indexed, the
/// open shoot, its viewer and Export page. What every window shares (the
/// write queue, settings, Labs) is in `AppModel`.
@MainActor @Observable
final class WindowModel {
    struct Indexing: Equatable {
        var folderName: String
        var location: FolderLocation
        var listing = true
        var done = 0
        var total = 0
        var secondsLeft: Double?
        var photosPerSecond: Double?
        /// Folders and photos found so far below the picked folder.
        var looked: (folders: Int, photos: Int, own: Int) = (0, 0, 0)
        /// What to open isn't clear: asked before any photo is read.
        var question: FolderQuestion?
        /// Making the demo shoot (done/total: photos made), before indexing it.
        var preparing = false

        static func == (a: Indexing, b: Indexing) -> Bool {
            a.folderName == b.folderName && a.location == b.location && a.listing == b.listing && a.done == b.done && a.total == b.total
                && a.secondsLeft == b.secondsLeft && a.photosPerSecond == b.photosPerSecond && a.looked == b.looked
                && a.question == b.question && a.preparing == b.preparing
        }
    }

    struct Shoot: Equatable {
        var folder: URL
        var folderName: String
        var location: FolderLocation
        var index: ShootIndex
        /// The volume writes must land on; nil: this location can't be written.
        var volume: VolumeIdentity?
        /// Scores as shown, by photo ID: from indexing, then each change.
        var scores: [String: Score] = [:] { didSet { updateShown() } }
        /// What the grid and the viewer show (reset when the shoot closes).
        var filter = PhotoFilter.none { didSet { if filter != oldValue { updateShown() } } }
        /// Each photo's day, in `index.photos` order.
        let days: [ShotDay?]
        /// Its folders with their photos; empty for one folder.
        let groups: [FolderGroup]
        /// Each photo's group (`FolderGroup.id`), in `index.photos` order.
        let folderIDs: [String]
        private let groupsByID: [String: FolderGroup]
        /// Each photo's place in `index.photos`, by ID.
        let positions: [String: Int]
        /// Every day the shoot covers (nil: photos without a date).
        let shootDays: Set<ShotDay?>
        /// The subfolders its photos are in (`Photo.folder`), each holding
        /// its own photos' sidecars (also one with no photos left); just ""
        /// when they're all in `folder`.
        let subfolders: [String]
        /// What its photos are called on screen.
        let names: ShootNames
        /// Video clips among its photos.
        let clips: Int
        /// Runs of frames from one press of the shutter, by position.
        let bursts: Bursts
        /// Positions in `index.photos` of the photos the filter shows, in
        /// order. Rebuilt in one pass when a score or the filter changes.
        private(set) var shown: [Int] { didSet { if shown != oldValue { burstMarks = Self.marks(shown: shown, bursts: bursts) } } }
        /// How each shown burst frame sits among the shown photos, by
        /// position (the grid's bar and count).
        private(set) var burstMarks: [Int: BurstMark] = [:]
        /// Write status of photos with unsaved changes.
        var statuses: [String: SidecarWriteQueue.Status] = [:]
        /// Each unsettled photo's changes not yet on disk.
        var pending: [String: SidecarIntent] = [:]
        /// Where each status's sidecar is: a row can be resolved even when
        /// its photo isn't in this index (a write that was running when the
        /// folder was opened again, for a photo gone since).
        var statusLocations: [String: SidecarLocation] = [:]
        /// Unsaved changes from an earlier session for photos that are gone
        /// or changed (another photo has the name): never written; the user
        /// discards them.
        var strayChanges: [PendingScore] = []
        /// Unsaved changes from an earlier session waiting for a sidecar
        /// that can't be read.
        var waitingForUnreadable: [PendingScore] = []
        /// Unsaved changes from an earlier session that can't be matched to
        /// the photo under their name, because it (or the photo they were
        /// made on) couldn't be identified: never written; kept until a
        /// later open matches them or the user discards them.
        var unidentifiedChanges: [PendingScore] = []
        /// When each photo's change still on its way to disk set out (queued,
        /// running long, or failed for want of a connection): "Saving"
        /// shows only once one has taken over a second.
        var savingSince: [String: ContinuousClock.Instant] = [:]

        init(folder: URL, folderName: String, location: FolderLocation, index: ShootIndex, volume: VolumeIdentity?) {
            self.folder = folder
            self.folderName = folderName
            self.location = location
            self.index = index
            self.volume = volume
            days = index.photos.map { ShotDay($0.metadata?.captureTime) }
            positions = Dictionary(index.photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            shootDays = Set(days)
            subfolders = Set(index.photos.map(\.photo.folder) + index.sidecarFolders + index.withoutPhotos).sorted()
            names = index.tree.map { ShootNames(folders: $0.folders + $0.unreadable) } ?? ShootNames(cameraFolders: index.card.map { $0.folders + $0.unreadable.filter { CardLayout.isCameraFolder(CardText.last($0)) } } ?? [])
            groups = FolderGroup.groups(of: index)
            // Each folder's name looked at once, not each photo's.
            var ids: [String: String] = [:]
            let grouped = !groups.isEmpty
            folderIDs = index.photos.map { photo in
                guard grouped else { return "" }
                let folder = photo.photo.folder
                if let id = ids[folder] { return id }
                let id = FolderGroup.id(of: folder, in: index)
                ids[folder] = id
                return id
            }
            groupsByID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            clips = index.photos.count { $0.photo.clip != nil }
            bursts = Bursts(index.photos)
            shown = Array(index.photos.indices)
            burstMarks = Self.marks(shown: shown, bursts: bursts)
        }

        /// The score shown for the photo at `position` in `index.photos`.
        func score(at position: Int) -> Score {
            let photo = index.photos[position]
            return scores[photo.id] ?? photo.score
        }

        private mutating func updateShown() {
            guard filter.isActive else {
                if shown.count != index.photos.count { shown = Array(index.photos.indices) }
                return
            }
            let filter = filter
            shown = index.photos.indices.filter { filter.matches(score(at: $0), day: days[$0], folder: folderIDs[$0], media: medium(at: $0)) }
        }

        /// Photos `filter` would show, in order (one pass).
        func photos(matching filter: PhotoFilter) -> [IndexedPhoto] {
            guard filter.isActive else { return index.photos }
            return index.photos.indices.filter { filter.matches(score(at: $0), day: days[$0], folder: folderIDs[$0], media: medium(at: $0)) }.map { index.photos[$0] }
        }

        /// How many of the photos and clips the filter shows are clips.
        var shownClips: Int { clips == 0 ? 0 : filter.isActive ? shown.count { medium(at: $0) == .video } : clips }

        /// Photos the filter shows, in order.
        var shownPhotos: [IndexedPhoto] { filter.isActive ? shown.map { index.photos[$0] } : index.photos }

        /// The filter lists' counts.
        var filterCounts: FilterCounts {
            FilterCounts(index.photos.indices.lazy.map { (score: score(at: $0), day: days[$0], folder: folderIDs[$0], media: medium(at: $0)) }, filter: filter)
        }

        /// The photo to keep in view for `id` when it may be hidden: itself
        /// if shown, else the nearest shown photo after it, else before it.
        func nearestShown(to id: String) -> String? {
            guard let position = index.photos.firstIndex(where: { $0.id == id }) else { return shown.first.map { index.photos[$0].id } }
            let i = Self.insertionPoint(of: position, in: shown)
            if i < shown.count { return index.photos[shown[i]].id }
            return shown.last.map { index.photos[$0].id }
        }

        /// Where `position` is, or would go, in the sorted `list`.
        static func insertionPoint(of position: Int, in list: [Int]) -> Int {
            var low = 0, high = list.count
            while low < high {
                let mid = (low + high) / 2
                if list[mid] < position { low = mid + 1 } else { high = mid }
            }
            return low
        }

        func score(_ id: String) -> Score {
            scores[id] ?? photo(id)?.score ?? .none
        }

        /// Counts as shown: from indexing, with every change since.
        var rated: Int { stats.rated }
        var rejected: Int { stats.rejected }
        var unrated: Int { stats.unrated }

        typealias Stats = (rated: Int, rejected: Int, unrated: Int)

        /// The header's counts, in one pass.
        var stats: Stats {
            var c: Stats = (0, 0, 0)
            for i in index.photos.indices {
                let s = score(at: i)
                if s.isRejected { c.rejected += 1 } else if s.rating == .unrated { c.unrated += 1 } else { c.rated += 1 }
            }
            return c
        }

        /// Photos whose changes aren't on disk and need attention.
        var problems: Int {
            statuses.values.count {
                if case .pending = $0 { return false }
                return true
            } + strayChanges.count + waitingForUnreadable.count + unidentifiedChanges.count
        }

        func photo(_ id: String) -> IndexedPhoto? { positions[id].map { index.photos[$0] } }

        /// Where `photo`'s sidecar is written.
        func sidecarLocation(of photo: Photo, on volume: VolumeIdentity) -> SidecarLocation {
            SidecarLocation(folder: ShootFolder.url(photo.folder, in: folder), volume: volume, sidecarName: photo.sidecarName)
        }

        /// The subfolder `location` is in, at any path the folder was known
        /// by (a share the Files app reconnected comes back under another
        /// one); nil when it isn't one of this shoot's.
        func subfolder(of location: SidecarLocation) -> String? {
            subfolders.first { SidecarLocation.sameFolder(location.folder, ShootFolder.url($0, in: folder)) }
        }

        /// The ID of the photo whose sidecar `location` is (it may be gone
        /// from the index); nil when the folder isn't one of this shoot's, or
        /// it's of a clip this shoot doesn't show (listed as elsewhere).
        func photoID(at location: SidecarLocation) -> String? {
            guard let folder = subfolder(of: location), index.notShown[folder]?.contains(location.sidecarName.lowercased()) != true else { return nil }
            return Photo.id(folder: folder, stem: String(location.sidecarName.dropLast(4)))
        }

        /// The group of the photo at `position`.
        func group(at position: Int) -> FolderGroup? {
            groups.isEmpty || !folderIDs.indices.contains(position) ? nil : groupsByID[folderIDs[position]]
        }

        func medium(at position: Int) -> MediaKind { index.photos[position].photo.clip == nil ? .photo : .video }

        /// The same shoot in another order: everything known about its
        /// photos stays (it's kept by ID).
        func ordered(byFolder: Bool) -> Shoot {
            let index = index.ordered(byFolder: byFolder)
            guard index != self.index else { return self }
            var new = Shoot(folder: folder, folderName: folderName, location: location, index: index, volume: volume)
            new.scores = scores
            new.statuses = statuses
            new.pending = pending
            new.statusLocations = statusLocations
            new.strayChanges = strayChanges
            new.waitingForUnreadable = waitingForUnreadable
            new.unidentifiedChanges = unidentifiedChanges
            new.savingSince = savingSince
            new.filter = filter
            return new
        }

        /// Whether `location` is in a folder this shoot covers and shows
        /// no photos of: nothing is known about them, so nothing of theirs
        /// is offered to be discarded.
        func isWithoutPhotos(_ location: SidecarLocation?) -> Bool {
            guard let location, let folder = subfolder(of: location) else { return false }
            return index.withoutPhotos.contains(folder)
        }

        func isSidecar(_ location: SidecarLocation, of photo: Photo) -> Bool {
            location.sidecarName == photo.sidecarName && subfolder(of: location) == photo.folder
        }

        /// A shown frame of a burst: whether the shown photo before and after
        /// it are of the same burst, and its place among the burst's shown
        /// frames (1-based).
        struct BurstMark: Equatable {
            var joinsPrevious: Bool
            var joinsNext: Bool
            var frame: Int
            var count: Int
        }

        /// The grid's tiles with bursts collapsed: one per burst, its pick,
        /// except the bursts in `expanded` (by index), which show every
        /// shown frame. Single shots as always.
        func collapsedPositions(expanded: Set<Int>) -> [Int] {
            var out: [Int] = []
            var i = 0
            while i < shown.count {
                guard let b = bursts.burst(at: shown[i]), !expanded.contains(b) else {
                    out.append(shown[i])
                    i += 1
                    continue
                }
                var end = i + 1
                while end < shown.count, bursts.burst(at: shown[end]) == b { end += 1 }
                out.append(Self.pick(shown[i ..< end], score: score(at:)))
                i = end
            }
            return out
        }

        /// A collapsed burst's tile: its best-rated frame (not rejected),
        /// else the first.
        static func pick(_ frames: ArraySlice<Int>, score: (Int) -> Score) -> Int {
            var best: Int?, stars = -1
            for p in frames {
                let s = score(p)
                if !s.isRejected, s.rating.stars > stars { best = p; stars = s.rating.stars }
            }
            // Best-rated, else the first not rejected, else the first.
            return best ?? frames.first!
        }

        static func marks(shown: [Int], bursts: Bursts) -> [Int: BurstMark] {
            guard !bursts.isEmpty else { return [:] }
            var marks: [Int: BurstMark] = [:]
            var i = 0
            while i < shown.count {
                guard let b = bursts.burst(at: shown[i]) else { i += 1; continue }
                var end = i + 1
                while end < shown.count, bursts.burst(at: shown[end]) == b { end += 1 }
                for k in i ..< end {
                    marks[shown[k]] = BurstMark(joinsPrevious: k > i, joinsNext: k < end - 1, frame: k - i + 1, count: end - i)
                }
                i = end
            }
            return marks
        }
    }

    enum Screen: Equatable {
        /// The start screen, with a message when opening a folder failed.
        case start(message: String?)
        case indexing(Indexing)
        case shoot(Shoot)
    }

    private(set) var screen: Screen = .start(message: nil) {
        didSet {
            // A shoot opened, closed or swapped: its own save status, not the last one's.
            if case .shoot(let now) = screen, case .shoot(let before) = oldValue, now.folder == before.folder { return }
            refreshSaving()
            // Back at the start: what's unsaved elsewhere, read afresh.
            if case .start = screen { Task { [app] in await app.refreshEarlier() } }
        }
    }
    /// A folder of the open shoot with photos right in it (a card's first).
    var openPhotoFolder: URL? {
        guard case .shoot(let shoot) = screen else { return nil }
        return ShootFolder.url((shoot.index.card?.folders ?? shoot.index.tree?.folders)?.first ?? "", in: shoot.folder)
    }

    /// What `photo` of the open shoot is called on screen (`ShootNames`).
    func shownName(_ photo: Photo) -> String {
        guard case .shoot(let shoot) = screen else { return photo.stem }
        return shoot.names.name(photo)
    }

    /// The photo whose sidecar `location` is, as it's called on screen; it
    /// may be gone.
    func shownName(at location: SidecarLocation) -> String {
        let stem = String(location.sidecarName.dropLast(4))
        guard case .shoot(let shoot) = screen, let folder = shoot.subfolder(of: location) else { return stem }
        return shoot.names.name(stem, in: folder)
    }

    /// Changes not on disk yet, this session's and earlier ones', in
    /// `folder` of the open card, which shows no photos (it can't be read,
    /// or is empty).
    func waiting(in folder: String, of shoot: Shoot) -> Int {
        (app.earlierRecords.map(\.location) + app.unsettled.keys).count { $0.volume == shoot.volume && shoot.subfolder(of: $0) == folder }
    }

    /// Opens the shoot again from its folder, with its filter: for a camera
    /// folder that couldn't be read before.
    func reopen() async {
        let mine = generation
        // A tap already made is saved on the device first.
        _ = await scoringTail?.value
        guard mine == generation, case .shoot(let before) = screen, viewer == nil, export == nil, closePrompt == nil,
              before.folder != demoSession else { return }
        let last = lastViewed, collapsed = burstsCollapsed, bar = filterBarOpen, dividers = byFolder, away = folded, wasZen = zen
        // What it was opened as, without asking again.
        await open(before.folder, displayName: givenName,
                   answer: before.index.tree == nil ? .thisFolder : .withSubfolders)
        guard case .shoot(var now) = screen, now.folder == before.folder else { return }
        now.filter = before.filter
        now.filter.folders.formIntersection(now.groups.map(\.id))
        // Its buttons show only where there are both.
        if now.clips == 0 || now.clips == now.index.photos.count { now.filter.media = [] }
        screen = .shoot(now)
        // After the shoot: it's put in this order.
        byFolder = dividers
        folded = away.intersection(now.groups.map(\.id))
        lastViewed = last
        burstsCollapsed = collapsed
        filterBarOpen = bar
        zen = wasZen
    }

    /// The open shoot's folder, if any.
    var openFolder: URL? {
        if case .shoot(let shoot) = screen { return shoot.folder }
        return nil
    }
    /// The photo last opened from the grid, outlined when you come back.
    var lastViewed: String?
    /// The open viewer, over the grid.
    private(set) var viewer: ViewerModel?
    /// A connected TV: the open shoot's photo shows on it.
    let tv = TVModel()
    /// The viewer's key responder, for the menu bar's viewer items.
    @ObservationIgnored weak var viewerKeys: KeyResponderView?
    /// What every window shares.
    let app: AppModel
    /// Where the grid shows now (Settings shows its columns).
    var gridPlace: GridColumns.Place?
    private var fileSystem: any FileSystem { app.fileSystem }
    private var writeFS: any SidecarFileSystem { app.writeFS }
    private var exportFS: any ExportFileSystem { app.exportFS }
    var queue: SidecarWriteQueue { app.queue }
    var scoringUnavailable: String? { app.scoringUnavailable }
    /// The app's settings, or the tour's own while it runs.
    var settings: AppSettings { tourSettings ?? app.settings }
    var labs: LabsModel { app.labs }
    var cardTest: CardTestModel { app.cardTest }
    var photosLibrary: any PhotosLibrary { app.photosLibrary }
    var photosAlbums: any PhotosAlbums { app.photosAlbums }
    var photosRecord: PhotosRecord { app.photosRecord }
    /// Star and Label tap values (pins change them in the value list).
    var defaultRating: Rating {
        get { settings.defaultRating }
        set { settings.defaultRating = newValue }
    }
    var defaultLabel: ColorLabel {
        get { settings.defaultLabel }
        set { settings.defaultLabel = newValue }
    }
    var nextPhotoAfterRating: Bool { settings.nextPhotoAfterRating }
    /// Not in Zen, whatever the setting says.
    var showAFOverlay: Bool { settings.showAFOverlay && !zen }
    /// The details panel stays open across photos until closed.
    var detailsOpen = false
    /// The side of the iPhone Duo's column of toolbar items, as the grid
    /// or viewer last saw it (nil: none; Settings shows the column's
    /// options only with one).
    var barColumn: HorizontalEdge?
    /// Folders nothing may be written in (app-wide).
    var readOnlyFolders: Set<String> {
        get { app.readOnlyFolders }
        set { app.readOnlyFolders = newValue }
    }
    /// Bumped by every `open`, `cancel` and `close`; results of an older
    /// request are dropped.
    private var generation = 0
    /// The indexing run, so Cancel can stop it.
    private var running: Task<Result<ShootIndex, any Error>, Never>?
    /// The folder whose security-scoped access the app holds (while
    /// indexing and while its shoot is open).
    private var accessed: URL?

    init(app: AppModel) {
        self.app = app
        app.add(self)
    }

    /// A window with its own `AppModel` (tests, and the app until windows
    /// are kept per scene).
    convenience init(fileSystem: any FileSystem = LocalFileSystem(), writeFS: any SidecarFileSystem = LocalFileSystem(),
                     exportFS: any ExportFileSystem = LocalFileSystem(),
                     photosLibrary: any PhotosLibrary = PhotoKitLibrary(), photosAlbums: any PhotosAlbums = PhotoKitLibrary(),
                     photosRecordURL: URL = ExportModel.recordURL, journalURL: URL = AppModel.defaultJournalURL,
                     labsURL: URL? = LabsModel.defaultHistoryURL, cardTestURL: URL? = CardTestModel.defaultURL,
                     defaults: UserDefaults = .standard, reconnectQuiet: Duration = Reconnector.quiet) {
        self.init(app: AppModel(fileSystem: fileSystem, writeFS: writeFS, exportFS: exportFS,
                                photosLibrary: photosLibrary, photosAlbums: photosAlbums, photosRecordURL: photosRecordURL,
                                journalURL: journalURL, labsURL: labsURL, cardTestURL: cardTestURL, defaults: defaults,
                                reconnectQuiet: reconnectQuiet))
    }

    var columnCounts: [String: Int] { app.columnCounts }
    func gridColumns(for place: GridColumns.Place) -> Int { app.gridColumns(for: place) }
    func setGridColumns(_ count: Int, for place: GridColumns.Place) { app.setGridColumns(count, for: place) }
    func resetAllGridColumns() { app.resetAllGridColumns() }

    /// The open folder's `displayName`, for opening it again.
    private var givenName: String?

    /// Indexes `url` (from the folder picker, or a test fixture) and opens
    /// its shoot. Returns when indexing ends, is cancelled or is replaced.
    /// `dngIsRAW`: `.dng` files are RAWs (the demo shoot only).
    /// `displayName`: shown instead of the folder's name (the demo's).
    /// `answer`: to what it would ask about subfolders; nil: it asks.
    func open(_ url: URL, dngIsRAW: Bool = false, displayName: String? = nil, answer: FolderChoice? = nil) async {
        if export?.isRunning == true { return }
        closePrompt = nil
        // Opening a folder (or the demo) retires the start screen's demo card.
        app.demoCardDone = true
        pickFolderOnStart = false
        export?.close()
        export = nil
        stop()
        endDemo(keeping: url)
        // A viewer never outlives its shoot (it reads the open shoot's filter).
        viewer?.close()
        viewer = nil
        tv.clear()
        filterBarOpen = false
        burstsCollapsed = false
        zen = false
        byFolder = false
        folded = []
        gridJump = nil
        generation += 1
        let mine = generation
        openElsewhere = nil
        // The last shoot's messages aren't this one's.
        lastError = nil
        cardTestError = nil
        // An earlier open this one replaces is over, even if this one is refused.
        opening = nil
        // One window per folder: taken at once, so two windows picking the
        // same folder can't both win.
        if let clash = app.claim(url, .shoot, for: self) {
            refuseOpenElsewhere(displayName ?? FolderName.of(url), clash)
            return
        }
        givenName = displayName
        if url.isFileURL, url.startAccessingSecurityScopedResource() { accessed = url }
        let location = app.location(of: url)
        // After its volume was read: a card's own name comes from there.
        let name = displayName ?? FolderName.of(url)
        opening = url
        screen = .indexing(Indexing(folderName: name, location: location))
        // What this session saved here before is about to be read fresh from
        // disk. Forgotten before the read: a write that lands during
        // indexing is newer than the read, so it stays and is announced.
        // Off the main actor: a hung card or share mustn't freeze the screen.
        let writeFS = self.writeFS
        let early = await BlockingIO.run { try? writeFS.volumeIdentity(of: url) }
        guard mine == generation else { return }
        // The same folder by another path (a share reached two ways) is the
        // same folder too: two windows would write the same sidecars. Checked
        // against folders claimed earlier; a later claim checks against this.
        if let clash = await sameFolderClaimedEarlier(url, .shoot) {
            guard mine == generation else { return }
            stop()
            opening = nil
            refuseOpenElsewhere(name, clash)
            return
        }
        guard mine == generation else { return }
        if let early {
            await queue.forgetSettled(in: url, on: early)
            guard mine == generation else { return }
        }
        let fs = fileSystem
        let inFlight = app.indexInFlight(for: url)
        let start = ProcessInfo.processInfo.systemUptime
        let thermalStart = Benchmark.thermalState()
        let reporter = ProgressThrottle { [weak self] progress in
            Task { @MainActor in self?.update(progress, generation: mine, since: start) }
        }
        let willRead: @Sendable ([String]) async throws -> Void = { [weak self] subfolders in
            try await self?.willRead(subfolders, of: url, on: early, generation: mine)
        }
        let ask: @Sendable (FolderQuestion) async -> FolderChoice = { [weak self] question in
            if let answer { return answer }
            return await self?.ask(question, generation: mine) ?? .cancel
        }
        // This folder alone: nothing to look for below it.
        let below = answer == .thisFolder ? nil : ask
        let own = Atomic(0)
        let looked = ProgressThrottle { [weak self] progress in
            Task { @MainActor in self?.looked(folders: progress.done, photos: progress.total, own: own.load(ordering: .relaxed), generation: mine) }
        }
        let task = Task.detached(priority: .userInitiated) { () -> Result<ShootIndex, any Error> in
            do {
                return .success(try await Indexer.index(url, using: fs, inFlight: inFlight, dngIsRAW: dngIsRAW, ask: below,
                                                        looking: { folders, photos, mine in
                                                            own.store(mine, ordering: .relaxed)
                                                            looked.report(IndexProgress(done: folders, total: photos))
                                                        },
                                                        willRead: willRead, progress: { reporter.report($0) }))
            } catch {
                return .failure(error)
            }
        }
        running = task
        let result = await task.value
        guard mine == generation else { return }
        running = nil
        opening = nil
        switch result {
        case .success(let index):
            // Labs' history is for real folders.
            if url != demoSession {
                labs.recordOpen(url, location: location, photos: index.photos.count,
                                seconds: ProcessInfo.processInfo.systemUptime - start, thermalStart: thermalStart)
            }
            let volume = await BlockingIO.run { try? writeFS.volumeIdentity(of: url) }
            guard mine == generation else { return }
            // What waits in a folder it can't show is said from the
            // start (`CardNotes`), not a moment later.
            if !index.withoutPhotos.isEmpty {
                await app.refreshEarlier()
                guard mine == generation else { return }
            }
            thumbnails = ThumbnailCache(folder: url, fs: fileSystem)
            // On screen first, so the queue's events for it land.
            // The name as it is now: a card can be named in another window meanwhile.
            let opened = Shoot(folder: url, folderName: displayName ?? FolderName.of(url), location: location, index: index, volume: volume)
            let subfolders = opened.subfolders
            screen = .shoot(opened)
            // Nothing is ever written to a read-only folder, a replay neither.
            guard let volume, !readOnlyFolders.contains(url.folderKey) else { return }
            // Unsaved changes from an earlier session.
            var current: [String: [String: (photo: PhotoCheck, onDisk: SidecarFields?)]] = [:]
            var mainFiles: [String: [String: FileFingerprint]] = [:]
            for photo in index.photos {
                current[photo.photo.folder, default: [:]][photo.photo.sidecarName] = (Self.check(photo), photo.sidecar.fields)
                if case .file(let file) = Self.mainFile(photo) { mainFiles[photo.photo.folder, default: [:]][photo.photo.sidecarName] = file }
            }
            // Folder by folder: a name in one never matches another's photo.
            // Not of a folder the shoot shows no photos of: it would call
            // them gone, and offer to discard their changes. They're kept,
            // and the grid says how many wait there.
            for subfolder in subfolders where !index.withoutPhotos.contains(subfolder) {
                let left = await queue.replayJournal(in: ShootFolder.url(subfolder, in: url), on: volume,
                                                     current: current[subfolder] ?? [:], mainFiles: mainFiles[subfolder] ?? [:],
                                                     notShown: index.notShown[subfolder] ?? [])
                guard mine == generation, case .shoot(var shoot) = screen else { return }
                shoot.strayChanges += left.differentPhoto
                shoot.waitingForUnreadable += left.unreadableSidecar
                shoot.unidentifiedChanges += left.unidentified
                screen = .shoot(shoot)
            }
            // Then every photo the queue knows here (this session's writes
            // too, settled or not), through the ordered event stream.
            for subfolder in subfolders { await queue.announce(in: ShootFolder.url(subfolder, in: url), on: volume) }
            // The replay took some on: they're this folder's now.
            await app.refreshEarlier()
        case .failure(let error):
            releaseAccess()
            app.release(.shoot, for: self)
            endDemo()
            if let inside = error as? HeldInside {
                refuseOpenElsewhere(inside.folder.lastPathComponent, inside.clash)
                return
            }
            screen = .start(message: Self.message(for: error, folderName: displayName ?? FolderName.of(url), location: location))
        }
    }

    private var answering: CheckedContinuation<FolderChoice, Never>?

    /// Shows `question` on the indexing screen and waits for `answer(_:)`.
    private func ask(_ question: FolderQuestion, generation mine: Int) async -> FolderChoice {
        guard mine == generation, case .indexing(var state) = screen else { return .cancel }
        state.question = question
        screen = .indexing(state)
        return await withCheckedContinuation { answering = $0 }
    }

    /// The user's answer to what's asked on the indexing screen.
    func answer(_ choice: FolderChoice) {
        guard case .indexing(var state) = screen, state.question != nil else { return }
        if choice == .cancel { return cancel() }
        state.question = nil
        screen = .indexing(state)
        answering?.resume(returning: choice)
        answering = nil
    }

    /// Doesn't wait for the look through the subfolders: opens the photos
    /// right in the folder.
    func openThisFolderOnly() async {
        guard case .indexing(let state) = screen, state.listing, let opening else { return }
        await open(opening, displayName: givenName, answer: .thisFolder)
    }

    private func looked(folders: Int, photos: Int, own: Int, generation mine: Int) {
        guard mine == generation, case .indexing(var state) = screen, state.listing, state.question == nil else { return }
        state.looked = (folders, photos, own)
        screen = .indexing(state)
    }

    /// A folder inside the one being opened is another window's.
    private struct HeldInside: Error {
        let folder: URL
        let clash: AppModel.Clash
    }

    /// The sidecars in `subfolders` of `url`, the folder being opened, are
    /// about to be read. What `open` did for `url` itself, for the ones
    /// inside it: this window's alone, under `url`'s access, and read afresh
    /// (`SidecarWriteQueue.forgetSettled`).
    private func willRead(_ subfolders: [String], of url: URL, on volume: VolumeIdentity?, generation mine: Int) async throws {
        guard mine == generation else { throw CancellationError() }
        let folders = subfolders.map { ShootFolder.url($0, in: url) }
        let inside = folders.filter { $0 != url }
        if !inside.isEmpty {
            if let clash = app.claimInside(inside, for: self) {
                throw HeldInside(folder: inside.first { app.clash(at: $0, excluding: self) != nil } ?? inside[0], clash: clash)
            }
            // By another path too, whoever claimed it first: a window that
            // did after `url` couldn't know of these.
            let others = app.foldersClaimed(besides: self), exportFS = self.exportFS
            let same = await BlockingIO.run { inside.flatMap { folder in others.filter { exportFS.isSameFolder(folder, as: $0) }.map { (folder, $0) } } }
            guard mine == generation else { throw CancellationError() }
            // Let go at once: the other window may be checking against this one.
            if let (held, clash) = same.lazy.compactMap({ pair in self.app.clash(at: pair.1, excluding: self).map { (pair.0, $0) } }).first {
                app.release(.shoot, for: self)
                throw HeldInside(folder: held, clash: clash)
            }
        }
        app.access.opened(url, sidecarsIn: folders)
        guard let volume else { return }
        for folder in inside {
            await queue.forgetSettled(in: folder, on: volume)
            guard mine == generation else { throw CancellationError() }
        }
    }

    // MARK: Demo

    /// The demo run this window has open (its copy of the demo shoot).
    private(set) var demoSession: URL?

    /// The open shoot is the demo: its chip says so and Export stops at
    /// its screen (D6). Nothing about it is kept after End.
    var isDemo: Bool { demoSession != nil && openFolder == demoSession }

    static let demoName = "Demo shoot"

    /// The guided tour over the demo, when this run has one.
    private(set) var tour: DemoTour?

    /// The tour's finish card asked for the folder picker: the start
    /// screen opens it once it shows.
    var pickFolderOnStart = false

    /// What the tour's steps watch.
    var tourObserved: DemoTour.Observed {
        DemoTour.Observed(inViewer: viewer != nil, photo: viewer?.index,
                          zoomPercent: viewer.map { $0.zoom > 0 ? Int(($0.zoom * 100).rounded()) : 0 },
                          zoomedIn: viewer?.zoomedIn ?? false,
                          detailsOpen: detailsOpen, afOverlay: settings.showAFOverlay,
                          inBurst: viewer.map { $0.bursts.range(at: $0.index) != nil } ?? false,
                          burstRest: viewer.map { rejectRestTargets(of: $0.current.id).count } ?? 0,
                          filterBarOpen: filterBarOpen, fiveStars: filter.kinds.contains(.stars(5)),
                          exportOpen: export != nil, scored: tourScored,
                          score: viewer.map { currentScore($0.current.id) }, tapStars: settings.defaultRating.stars,
                          tapLabel: settings.defaultLabel,
                          rejectingRest: rejectingRest, shown: shownPositions?.count ?? 0)
    }

    /// Score changes made while the tour runs (its steps watch them).
    private var tourScored = DemoTour.Scored()

    /// `changed`: false for a press that changed nothing (the photo had it already).
    private func tourRecord(_ kind: DemoTour.Scored.Kind, changed: Bool = true) {
        guard let tour else { return }
        if changed { tourScored.record(kind) } else { tourScored.recordUnchanged(kind) }
        // Straight to the tour, not only through the overlay's onChange: a
        // change made as a menu closes (Reject the other frames) could
        // otherwise go unseen until the next one.
        tour.observe(tourObserved)
    }

    /// The tour's settings while it runs (nil: the app's): every step works
    /// as its hint says, and nothing the tour changes reaches yours.
    private(set) var tourSettings: AppSettings?

    /// Ends the tour; the demo shoot stays open to try things, with your
    /// settings back.
    func stopTour() {
        tour = nil
        tourSettings = nil
        tourScored = DemoTour.Scored()
    }

    /// Opens a fresh run of the demo shoot, generating it first if this
    /// device doesn't have it yet (shown as preparing, photo by photo).
    /// `tour`: with the guided tour over it.
    func openDemo(tour withTour: Bool = false) async {
        if export?.isRunning == true { return }
        cancel()
        let mine = generation
        let session = app.beginDemo()
        var preparing = Indexing(folderName: Self.demoName, location: FolderLocation.of(DemoStore.sessions))
        preparing.preparing = true
        screen = .indexing(preparing)
        let prepared = await BlockingIO.run { [weak self] in
            Result { () throws(DemoShoot.Failure) in
                try DemoStore.prepare(session) { done, total in
                    Task { @MainActor in self?.prepared(done, of: total, generation: mine) }
                }
            }
        }
        guard mine == generation else {
            // Cancelled meanwhile.
            await app.endDemo(session)
            return
        }
        switch prepared {
        case .success:
            demoSession = session
            await open(session, dngIsRAW: true, displayName: Self.demoName)
            if withTour, isDemo, demoSession == session {
                // Its starting point now: it hears only changes from here on.
                let settings = AppSettings.forTour(from: app.settings)
                DemoTour.prepare(settings)
                tourSettings = settings
                detailsOpen = false
                let tour = DemoTour()
                tour.observe(tourObserved)
                self.tour = tour
            }
        case .failure(let error):
            screen = .start(message: "The demo couldn’t be prepared: \(error).")
            let app = self.app
            Task { await app.endDemo(session) }
        }
    }

    private func prepared(_ done: Int, of total: Int, generation mine: Int) {
        guard mine == generation, case .indexing(var state) = screen, state.preparing else { return }
        state.done = done
        state.total = total
        screen = .indexing(state)
    }

    /// The demo run ends when its shoot closes or another folder opens.
    private func endDemo(keeping url: URL? = nil) {
        guard let session = demoSession, session != url else { return }
        demoSession = nil
        stopTour()
        let app = self.app
        Task { await app.endDemo(session) }
    }

    /// Opens the viewer at `id`.
    func openViewer(at id: String, screenPixels: Int) {
        // Not while Close asks (it's about the grid's shoot, and may close it).
        guard case .shoot(let shoot) = screen, closePrompt == nil else { return }
        lastViewed = id
        zenPhotoOnly = false
        tv.willShow(id)
        // A TV picture bigger than this screen: photos decoded for it.
        viewer = ViewerModel(folder: shoot.folder, photos: shoot.index.photos, bursts: shoot.bursts, startAt: id, names: shoot.names, fs: fileSystem,
                             screenPixels: max(screenPixels, tv.decodePixels), shown: { [weak self] in self?.shownPositions })
        viewer?.clipStart = { [weak self] in
            guard let self else { return (false, false) }
            return (self.settings.autoplayClips && UIAccessibility.isVideoAutoplayEnabled, self.app.clipSoundOn)
        }
    }

    /// The open shoot's grid thumbnails (a new cache with each shoot).
    private(set) var thumbnails = ThumbnailCache()

    /// The open Export page, over the grid.
    private(set) var export: ExportModel?

    /// Opens the Export page for the photos the grid shows now.
    func openExport() {
        guard case .shoot(let shoot) = screen, export == nil, closePrompt == nil else { return }
        let photos = shoot.shownPhotos
        let state = Self.exportScores(photos, in: shoot)
        export = ExportModel(folder: shoot.folder, photos: photos, filter: shoot.filter,
                             scores: state.scores, unsaved: state.unsaved, saving: state.saving,
                             shared: SharedNames(shoot.index.photos.map(\.photo), captureTimes: Dictionary(shoot.index.photos.compactMap { p in
                                 p.metadata?.captureTime.map { (p.id, $0) }
                             }, uniquingKeysWith: { a, _ in a })), shown: shoot.names,
                             notIncluded: CardText.leftOut(shoot.index, name: shoot.folderName),
                             collapsed: gridSections(of: shoot).count(where: \.isFolded),
                             settings: .init(inFlight: { [app] in app.indexInFlight(for: $0) }, chunk: { [app] in app.exportChunk(for: $0) }),
                             read: fileSystem, write: exportFS,
                             photosLibrary: photosLibrary, photosAlbums: photosAlbums, record: photosRecord)
        export?.claims = self
        export?.isDemo = isDemo
        export?.writesStalled = writesStalled
    }

    /// The export's photos' scores as shown, those not on disk yet, and
    /// whether any is still being saved.
    private static func exportScores(_ photos: [IndexedPhoto], in shoot: Shoot) -> (scores: [String: Score], unsaved: [String], saving: Bool) {
        var scores: [String: Score] = [:], unsaved: [String] = [], saving = false
        for photo in photos {
            scores[photo.id] = shoot.scores[photo.id] ?? photo.score
            guard let status = shoot.statuses[photo.id] else { continue }
            unsaved.append(photo.id)
            switch status {
            case .pending, .slow: saving = true   // a slow write may still land
            default: break
            }
        }
        return (scores, unsaved, saving)
    }

    /// Export's result → Review: back to the page, everything read again.
    func reviewExport() {
        guard let export, case .shoot(let shoot) = screen else { return }
        export.review()
        let state = Self.exportScores(export.photos, in: shoot)
        export.scoresChanged(scores: state.scores, unsaved: state.unsaved, saving: state.saving)
    }

    /// Closes the Export page (not while it's copying).
    func closeExport() {
        guard let export, !export.isRunning else { return }
        export.close()
        self.export = nil
    }

    /// The grid's filter bar is showing (closed again with each new shoot).
    var filterBarOpen = false

    /// The grid shows one tile per burst (the stack button). View only:
    /// filters, stats and Export still cover every frame. Expanded again
    /// with each new shoot.
    var burstsCollapsed = false {
        didSet { if burstsCollapsed != oldValue { expandedBursts = [] } }
    }
    /// Zen: the grid and viewer show only the photos, without their scores,
    /// and nothing rates them. What isn't saved yet, and errors, still show.
    /// View only: scores, the filter, saving and Export don't change. Off
    /// again with each new shoot, so scores never seem to be gone from one.
    var zen = false {
        didSet { if zen != oldValue { zenPhotoOnly = false } }
    }
    /// In Zen a tap on the viewer's photo hides its controls too.
    var zenPhotoOnly = false

    /// Not during the tour (its steps need the scores and buttons), nor
    /// while Close asks or Export is open.
    var canToggleZen: Bool {
        guard case .shoot = screen else { return false }
        return tour == nil && closePrompt == nil && export == nil
    }

    func toggleZen() {
        if canToggleZen { zen.toggle() }
    }

    /// Bursts opened in place while collapsed (by index into the bursts).
    var expandedBursts: Set<Int> = []

    /// A card's grid has a divider for each camera folder (its page's
    /// switch). A folder opened with its subfolders always has them.
    var byFolder = false {
        didSet {
            guard byFolder != oldValue else { return }
            folded = []
            // It goes by places in the order it was opened with.
            if let viewer { closeViewer(at: viewer.current.id) }
            // With videos the two are different orders, and bursts have
            // other places in each.
            guard case .shoot(let shoot) = screen, shoot.index.card != nil else { return }
            expandedBursts = []
            screen = .shoot(shoot.ordered(byFolder: byFolder))
        }
    }
    /// Folders folded away under their dividers (`FolderGroup.id`). View
    /// only, like collapsed bursts; all open with each new shoot.
    var folded: Set<String> = []
    /// Where the grid scrolls next (a tap on the folder page, folding): a
    /// grid ID.
    var gridJump: String?

    /// The folders the grid has dividers for, those with nothing to show too.
    var dividers: [FolderGroup] {
        guard case .shoot(let shoot) = screen, byFolder || shoot.index.tree != nil else { return [] }
        return shoot.groups
    }

    /// Every folder with a divider in the grid is folded; with none there
    /// (a filter shows nothing), every folder.
    func allFolded(_ groups: [FolderGroup], of shoot: Shoot) -> Bool {
        let open = groups.filter { !folded.contains($0.id) }
        guard !open.isEmpty else { return true }
        guard shoot.filter.isActive, !shoot.shown.isEmpty else { return false }
        return open.allSatisfy {
            Shoot.insertionPoint(of: $0.photos.lowerBound, in: shoot.shown) == Shoot.insertionPoint(of: $0.photos.upperBound, in: shoot.shown)
        }
    }

    /// A group's name on screen (the shoot's own folder by its name).
    func title(_ group: FolderGroup) -> String {
        guard group.title.isEmpty, case .shoot(let shoot) = screen else { return group.title }
        return shoot.folderName
    }

    /// The names of the folders `ids`, in the shoot's order.
    func folderTitles(_ ids: Set<String>) -> String {
        guard case .shoot(let shoot) = screen else { return "" }
        return shoot.groups.filter { ids.contains($0.id) }.map(title).joined(separator: ", ")
    }

    /// A part of the grid: a folder's divider with its tiles, or everything.
    struct GridSection: Identifiable {
        var group: FolderGroup?
        /// Its place among the shoot's folders.
        var groupIndex = 0
        var photos: [IndexedPhoto]
        /// The folder's photos and clips the filter shows, and how many of
        /// those are clips.
        var shown: Int
        var shownClips = 0
        var isFolded: Bool
        var id: String { group.map { WindowModel.dividerID($0.id) } ?? "" }
    }

    /// The grid ID of a folder's divider. A photo's ID is a path in the
    /// shoot's folder: it never starts with "/".
    nonisolated static func dividerID(_ group: String) -> String { "/" + group }
    nonisolated static func isDivider(_ gridID: String) -> Bool { gridID.hasPrefix("/") }

    /// What the grid shows, in order: every tile, under its folder's divider
    /// where there are any. A folder the filter shows nothing of is left out.
    func gridSections(of shoot: Shoot) -> [GridSection] {
        func tiles() -> [Int] { burstsCollapsed ? shoot.collapsedPositions(expanded: expandedBursts) : shoot.shown }
        let groups = dividers
        guard !groups.isEmpty else {
            // Everything: no copy of thousands of photos at each redraw.
            if !burstsCollapsed, !shoot.filter.isActive { return [GridSection(photos: shoot.index.photos, shown: shoot.shown.count, isFolded: false)] }
            return [GridSection(photos: tiles().map { shoot.index.photos[$0] }, shown: shoot.shown.count, isFolded: false)]
        }
        let tiles = tiles()
        return groups.enumerated().compactMap { index, group in
            func part(_ list: [Int]) -> ArraySlice<Int> {
                list[Shoot.insertionPoint(of: group.photos.lowerBound, in: list) ..< Shoot.insertionPoint(of: group.photos.upperBound, in: list)]
            }
            let visible = part(shoot.shown), shown = visible.count, isFolded = folded.contains(group.id)
            guard shown > 0 else { return nil }
            let shownClips = group.clips == 0 ? 0 : visible.count { shoot.medium(at: $0) == .video }
            return GridSection(group: group, groupIndex: index, photos: isFolded ? [] : part(tiles).map { shoot.index.photos[$0] }, shown: shown, shownClips: shownClips,
                               isFolded: isFolded)
        }
    }

    /// The photo a grid ID stands for: itself, or the first one shown under
    /// a divider.
    func photo(atGridID id: String) -> String? {
        guard Self.isDivider(id), case .shoot(let shoot) = screen else { return id }
        guard let group = shoot.groups.first(where: { Self.dividerID($0.id) == id }) else { return nil }
        let i = Shoot.insertionPoint(of: group.photos.lowerBound, in: shoot.shown)
        return i < shoot.shown.count ? shoot.index.photos[shoot.shown[i]].id : nil
    }

    /// The grid ID to scroll to for the photo `id`: its tile, or its
    /// folder's divider while that's folded.
    func gridID(for id: String) -> String? {
        guard case .shoot(let shoot) = screen, !dividers.isEmpty, let group = shoot.positions[id].flatMap(shoot.group(at:)),
              folded.contains(group.id) else { return gridTile(for: id) }
        return Self.dividerID(group.id)
    }

    /// The first tile in the row of the grid ID `id`, `columns` across; a
    /// divider is a row of its own.
    func rowStart(of id: String?, columns: Int) -> String? {
        guard let id, columns > 0, !Self.isDivider(id), case .shoot(let shoot) = screen else { return id }
        for section in gridSections(of: shoot) {
            if let i = section.photos.firstIndex(where: { $0.id == id }) { return section.photos[i - i % columns].id }
        }
        return id
    }

    /// Shows the folder `group` from its start (the folder page).
    func jump(to group: FolderGroup) {
        guard case .shoot(var shoot) = screen else { return }
        folded.remove(group.id)
        // Hidden by the filter: shown again, as asked for.
        func hidden() -> Bool { !shoot.shown.contains { shoot.folderIDs[$0] == group.id } }
        if hidden() { shoot.filter.folders = [] }
        if hidden() { shoot.filter = .none }
        if shoot.filter != filter { filter = shoot.filter }
        let id = Self.dividerID(group.id)
        // Without dividers its first photo, wherever that is.
        gridJump = dividers.isEmpty ? shoot.shown.first { shoot.folderIDs[$0] == group.id }.flatMap { gridTile(for: shoot.index.photos[$0].id) } : id
    }

    /// The tile that stands for `id` in the grid now: itself, or its
    /// collapsed burst's tile.
    func gridTile(for id: String) -> String? {
        guard case .shoot(let shoot) = screen else { return nil }
        guard burstsCollapsed, let position = shoot.positions[id], let b = shoot.bursts.burst(at: position),
              !expandedBursts.contains(b), let range = shoot.bursts.range(at: position) else { return id }
        let from = Shoot.insertionPoint(of: range.lowerBound, in: shoot.shown)
        let frames = shoot.shown[from...].prefix { range.contains($0) }
        guard !frames.isEmpty else { return id }
        return shoot.index.photos[Shoot.pick(ArraySlice(frames), score: shoot.score(at:))].id
    }

    /// The grid ID to keep at the top when the filter changes from `old`
    /// with `gridID` there (`gridTop(afterFilterChangeFrom:top:columns:)`).
    func gridTop(afterFilterChangeFrom old: PhotoFilter, gridID: String, columns: Int) -> String? {
        guard Self.isDivider(gridID) else { return gridTop(afterFilterChangeFrom: old, top: gridID, columns: columns).flatMap { self.gridID(for: $0) } }
        guard case .shoot(let shoot) = screen, let i = shoot.groups.firstIndex(where: { Self.dividerID($0.id) == gridID }) else { return nil }
        // Its divider, else the next folder's that shows something, else the last before it.
        let showing = Set(shoot.shown.lazy.compactMap { shoot.group(at: $0)?.id })
        let next = shoot.groups[i...].first { showing.contains($0.id) } ?? shoot.groups[..<i].last { showing.contains($0.id) }
        return next.map { Self.dividerID($0.id) }
    }

    /// The tile to keep at the grid's top when the filter changes from
    /// `old`: the first of `top`'s row (`columns` across), if it's still
    /// shown, else the nearest shown photo after it. (The grid's top can
    /// be any photo of its top row.) Rows are counted in the tiles the grid
    /// showed: with bursts collapsed, one per burst.
    func gridTop(afterFilterChangeFrom old: PhotoFilter, top: String, columns: Int) -> String? {
        guard case .shoot(let shoot) = screen, columns > 0, let topPosition = shoot.positions[top] else { return nil }
        var then = shoot
        then.filter = old
        let before = burstsCollapsed ? then.collapsedPositions(expanded: expandedBursts) : then.shown
        // Rows start anew under each divider.
        let from = dividers.isEmpty ? 0 : shoot.group(at: topPosition).map { Shoot.insertionPoint(of: $0.photos.lowerBound, in: before) } ?? 0
        var rowStart = before.firstIndex(of: topPosition).map { before[$0 - ($0 - from) % columns] } ?? topPosition
        // A collapsed burst's tile stands for all its frames: from its first.
        if burstsCollapsed, let b = shoot.bursts.burst(at: rowStart), !expandedBursts.contains(b) {
            rowStart = shoot.bursts.ranges[b].lowerBound
        }
        return shoot.nearestShown(to: shoot.index.photos[rowStart].id).flatMap(gridTile(for:))
    }

    /// The open shoot's filter.
    var filter: PhotoFilter {
        get {
            guard case .shoot(let shoot) = screen else { return .none }
            return shoot.filter
        }
        set {
            guard case .shoot(var shoot) = screen, shoot.filter != newValue else { return }
            shoot.filter = newValue
            screen = .shoot(shoot)
        }
    }

    /// Positions in the shoot of the photos the filter shows (all of them
    /// when no shoot is open).
    var shownPositions: [Int]? {
        guard case .shoot(let shoot) = screen else { return nil }
        return shoot.shown
    }

    /// Back to the grid, outlining the photo shown last.
    func closeViewer(at id: String) {
        lastViewed = id
        // Its folder opens again, so it's there to come back to.
        if case .shoot(let shoot) = screen, let group = shoot.positions[id].flatMap(shoot.group(at:)) { folded.remove(group.id) }
        viewer?.close()
        viewer = nil
        tv.viewerClosed()
    }

    /// Cancel during indexing: stops it, drops what was read, releases the
    /// folder and returns to the start screen. Nothing is written.
    func cancel() {
        // The Export page is over the grid, so a shoot never closes under
        // a running export (the run reads the shoot's folder).
        if export?.isRunning == true { return }
        export?.close()
        export = nil
        stop()
        endDemo()
        generation += 1
        closePrompt = nil
        opening = nil
        lastViewed = nil
        viewer?.close()
        viewer = nil
        tv.clear()
        tv.ended()
        thumbnails = ThumbnailCache()
        openElsewhere = nil
        lastError = nil
        cardTestError = nil
        screen = .start(message: nil)
    }

    /// Closes the open shoot.
    func close() {
        cancel()
    }

    /// The window is gone for good: a running export stops cleanly (the file
    /// in hand is finished or removed), then the shoot closes.
    func closeForGood() async {
        // An Export choice waiting for a lookup never starts now.
        export?.cancelWaiting()
        // A tap already made is saved on the device first (then the queue
        // writes it, window or not).
        _ = await scoringTail?.value
        if let export, export.isRunning {
            export.requestStop()
            while export.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        }
        cancel()
    }

    /// Decoded images go except the photo on screen (the rest are decoded
    /// again when needed); `thumbnails`: the grid's too.
    func dropCaches(thumbnails dropThumbnails: Bool) {
        viewer?.lowOnMemory()
        if dropThumbnails { thumbnails = ThumbnailCache() }
    }

    private func stop() {
        running?.cancel()
        running = nil
        answering?.resume(returning: .cancel)
        answering = nil
        releaseAccess()
        app.release(.shoot, for: self)
    }

    /// The window holding the folder this one tried to open, when it has a
    /// scene to show ("Show that window").
    private(set) var openElsewhere: String?

    /// This window's scene session ID (nil: not a scene's window, e.g. tests).
    var sceneID: String?

    private func refuseOpenElsewhere(_ name: String, _ clash: AppModel.Clash) {
        endDemo()
        openElsewhere = clash.window.sceneID
        screen = .start(message: Self.inUse(name, clash))
    }

    /// Why a folder can't be used here: what another window uses it for.
    static func inUse(_ name: String, _ clash: AppModel.Clash) -> String {
        switch clash.kind {
        case .shoot: "\(name) is open in another window."
        case .exportTarget: "\(name) is the target of an export in another window."
        }
    }

    /// Who holds the same folder as `url` by another path (a share reached
    /// two ways), among folders claimed before this window's `kind` claim.
    /// A later claim checks against this one, so only one of two loses.
    private func sameFolderClaimedEarlier(_ url: URL, _ kind: AppModel.ClaimKind) async -> AppModel.Clash? {
        let earlier = app.foldersClaimed(before: self, kind)
        guard !earlier.isEmpty else { return nil }
        let exportFS = self.exportFS
        let same = await BlockingIO.run { earlier.filter { exportFS.isSameFolder(url, as: $0) } }
        // The first still held (one may have been let go during the check).
        return same.lazy.compactMap { self.app.clash(at: $0, excluding: self) }.first
    }

    /// Brings the window holding the folder to the front.
    func showOpenElsewhere() {
        guard let id = openElsewhere else { return }
        Self.showWindow(sceneID: id)
    }

    /// Brings the window of scene session `id` to the front (if it's open).
    static func showWindow(sceneID id: String) {
        guard let session = UIApplication.shared.openSessions.first(where: { $0.persistentIdentifier == id }) else { return }
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: session))
    }

    private func releaseAccess() {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
    }

    private func update(_ progress: IndexProgress, generation mine: Int, since start: Double) {
        guard mine == generation, case .indexing(var state) = screen else { return }
        state.listing = false
        state.done = progress.done
        state.total = progress.total
        state.secondsLeft = progress.secondsLeft
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        state.photosPerSecond = elapsed >= 1 && progress.done > 0 ? Double(progress.done) / elapsed : nil
        screen = .indexing(state)
    }

    // MARK: Scoring

    /// Why nothing can be saved in `shoot`'s folder, or nil (the same
    /// checks the write path makes).
    func savingBlocked(_ shoot: Shoot) -> String? {
        if let scoringUnavailable { return scoringUnavailable }
        if readOnlyFolders.contains(shoot.folder.folderKey) { return "This folder is read-only." }
        if shoot.volume == nil { return "This location can’t be written to." }
        return nil
    }

    /// Why `id` can't be scored now, or nil.
    /// `forCardTest`: the card test's own change, which may change its photos.
    func scoringBlocked(_ id: String, forCardTest: Bool = false) -> String? {
        guard case .shoot(let shoot) = screen else { return scoringUnavailable ?? "No shoot open." }
        // The folder-wide checks, shared with the folder info's Ratings row.
        if let reason = savingBlocked(shoot) { return reason }
        guard let photo = shoot.photo(id) else { return "Unknown photo." }
        if case .unreadable = photo.sidecar { return "This photo’s sidecar can’t be read, so its score is unknown." }
        // A change would have to drop the earlier one: only the user does that.
        if shoot.strayChanges.contains(where: { shoot.isSidecar($0.location, of: photo.photo) })
            || shoot.unidentifiedChanges.contains(where: { shoot.isSidecar($0.location, of: photo.photo) }) {
            return Self.earlierChangeBlocks
        }
        // By the photo's own folder: on a card opened whole, a test of one
        // of its folders still holds.
        if !forCardTest, let test = cardTest.unrestored,
           test.matches(folder: ShootFolder.url(photo.photo.folder, in: shoot.folder), volume: shoot.volume),
           test.holds(sidecarName: photo.photo.sidecarName, photo: Self.check(photo)) {
            return "This photo is in a Labs card test. Restore its rating in Settings → Labs first."
        }
        return nil
    }

    /// Why a photo can't be scored while an unsaved change under its name
    /// may be another photo's.
    static let earlierChangeBlocks = "An unsaved change under this photo’s name may belong to another photo, so this one can’t be scored yet. Discard that change in Unsaved scores first."

    /// A change by Labs' card test: only on this photo (by its check) in
    /// this folder, and only over a sidecar that's there already.
    struct CardTestPin: Equatable {
        var folder: URL
        var photo: PhotoCheck
    }

    /// Why the card test's last change didn't go through (kept apart from
    /// `lastError`, which the viewer shows as an alert).
    private(set) var cardTestError: String?

    /// Applies `action` to the photo `id`: shown at once, saved on the
    /// device, then written by the queue. Returns false (nothing changed)
    /// when it can't be saved or scoring is blocked.
    /// `pin`: Labs' card test (see `CardTestPin`).
    @discardableResult
    func score(_ action: ScoreAction, photo id: String, pin: CardTestPin? = nil) async -> Bool {
        // One at a time, each from the score the previous one left, so
        // quick presses never compute from a stale score.
        let previous = scoringTail
        let changed = ChangedFlag()
        let mine = generation
        let task = Task { @MainActor in
            _ = await previous?.value
            // A tap still waiting when its shoot closed (or another opened)
            // is dropped: nothing to score, and no error for the next shoot.
            guard self.generation == mine else { return false }
            let result = await self.scoreNow(action, photo: id, pin: pin)
            changed.value = result.changed
            return result.ok
        }
        scoringTail = task
        let ok = await task.value
        // The tour counts only a real change (★★★★★ on a 5★ photo isn't
        // one), and notes one that changed nothing.
        if ok, pin == nil { tourRecord(DemoTour.Scored.kind(action), changed: changed.value) }
        return ok
    }

    /// Whether a queued score action changed the score (set when it ran).
    @MainActor private final class ChangedFlag { var value = false }

    /// Sets the photo's `xmp:Rating` to exactly `rating` (nil: none), the
    /// same way a tap changes it. Labs' card test restores ratings with it.
    @discardableResult
    func setRating(_ rating: String?, photo id: String, pin: CardTestPin) async -> Bool {
        let previous = scoringTail
        let mine = generation
        let task = Task { @MainActor in
            _ = await previous?.value
            guard self.generation == mine else { return false }
            return await self.change(photo: id, pin: pin) { before in
                var fields = SidecarFields(before)
                fields.rating = rating
                return (SidecarIntent(rating: .some(rating)), fields.score)
            }
        }
        scoringTail = task
        return await task.value
    }

    private var scoringTail: Task<Bool, Never>?

    /// `ok`: as `change`; `changed`: saved, and the score was different after.
    private func scoreNow(_ action: ScoreAction, photo id: String, pin: CardTestPin?) async -> (ok: Bool, changed: Bool) {
        var changed = false
        let ok = await change(photo: id, pin: pin) { before in
            let after = before.applying(action)
            guard after != before else { return nil }
            changed = true
            var intent = SidecarIntent()
            let (b, a) = (SidecarFields(before), SidecarFields(after))
            if a.rating != b.rating { intent.rating = .some(a.rating) }
            if a.label != b.label { intent.label = .some(a.label) }
            return (intent, after)
        }
        return (ok, ok && changed)
    }

    /// Journals and queues the change `make` derives from the photo's shown
    /// score (nil: nothing to change), then shows the new score.
    private func change(photo id: String, pin: CardTestPin?, _ make: (Score) -> (SidecarIntent, Score)?) async -> Bool {
        func refuse(_ reason: String) -> Bool {
            if pin == nil { lastError = reason } else { cardTestError = reason }
            return false
        }
        if pin != nil { cardTestError = nil }
        if let reason = scoringBlocked(id, forCardTest: pin != nil) { return refuse(reason) }
        if let pin {
            guard case .shoot(let open) = screen, open.folder == pin.folder,
                  let photo = open.photo(id), pin.photo.isKnown, Self.check(photo) == pin.photo,
                  case .fields = photo.sidecar else {
                return refuse("The tested shoot isn’t the open one any more.")
            }
        }
        guard case .shoot(let shoot) = screen, let volume = shoot.volume,
              let photo = shoot.photo(id), let onDisk = photo.sidecar.fields else { return false }
        guard let (intent, after) = make(shoot.score(id)) else { return true }
        let location = shoot.sidecarLocation(of: photo.photo, on: volume)
        let check = Self.check(photo)
        do {
            try await queue.enqueue(intent, at: location, shownOnDisk: onDisk, photo: check, mainFile: Self.mainFile(photo))
        } catch where error.code == EEXIST {
            return refuse(Self.earlierChangeBlocks)
        } catch {
            // Saving may have stopped for the session: say so lastingly.
            await app.noteJournalRefusal()
            return refuse("Couldn’t save the change on this device: \(error)")
        }
        guard case .shoot(var current) = screen, current.folder == shoot.folder else { return true }
        current.scores[id] = after
        screen = .shoot(current)
        return true
    }

    // MARK: Bursts

    /// The frames G would reject for the photo `id`: the other frames of
    /// its burst the grid shows (hidden frames are never touched), not
    /// rejected already, scorable now, and, unless "G rejects" is All,
    /// without stars (a colour label alone doesn't protect a frame). Empty
    /// off a burst.
    func rejectRestTargets(of id: String) -> [String] {
        eligibleRest(of: id).filter { scoringBlocked($0) == nil }
    }

    private func eligibleRest(of id: String) -> [String] {
        guard case .shoot(let shoot) = screen, let position = shoot.positions[id],
              let range = shoot.bursts.range(at: position) else { return [] }
        let all = settings.gRejectsAll
        // The burst's frames among the shown ones (sorted): one search.
        let from = Shoot.insertionPoint(of: range.lowerBound, in: shoot.shown)
        return shoot.shown[from...].prefix { range.contains($0) }.compactMap { p in
            guard p != position else { return nil }
            let score = shoot.score(at: p)
            guard !score.isRejected, all || score.rating == .unrated else { return nil }
            return shoot.index.photos[p].id
        }
    }

    /// A G is under way: another is ignored until it's done.
    private(set) var rejectingRest = false

    /// "Keep this, reject the rest": rejects `rejectRestTargets(of:)`, one
    /// at a time through the write queue like any change. Each frame is
    /// checked again in its turn, from its score then: one starred (or
    /// rejected) since G was pressed is left alone, and nothing more
    /// happens once the shoot is closed or another opened. Returns how many
    /// were rejected (changes, not frames already rejected). Frames that
    /// can't be scored now are left alone, and `lastError` says how many.
    @discardableResult
    func rejectRest(of id: String) async -> Int {
        guard !rejectingRest, case .shoot(let shoot) = screen else { return 0 }
        rejectingRest = true
        defer { rejectingRest = false }
        let folder = shoot.folder, mine = generation
        let skipped = eligibleRest(of: id).compactMap { scoringBlocked($0) }
        let errorBefore = lastError
        defer {
            // Not once the shoot is closed or another opened.
            if !skipped.isEmpty, generation == mine {
                // Each reason once; a refusal from a frame it did try is kept.
                var reasons: [String] = []
                for r in skipped where !reasons.contains(r) { reasons.append(r) }
                if let refused = lastError, refused != errorBefore, !reasons.contains(refused) { reasons.append(refused) }
                lastError = (skipped.count == 1 ? "1 frame wasn’t rejected. " : "\(skipped.count) frames weren’t rejected. ")
                    + reasons.joined(separator: "\n\n")
            }
        }
        var done = 0
        for target in rejectRestTargets(of: id) {
            let previous = scoringTail
            let task = Task { @MainActor () -> Bool in
                _ = await previous?.value
                guard self.generation == mine, case .shoot(let now) = self.screen, now.folder == folder,
                      self.rejectRestTargets(of: id).contains(target) else { return false }
                var changed = false
                let ok = await self.change(photo: target, pin: nil) { before in
                    guard !before.isRejected else { return nil }
                    changed = true
                    var intent = SidecarIntent()
                    let after = before.applying(.rejectTap)
                    let (b, a) = (SidecarFields(before), SidecarFields(after))
                    if a.rating != b.rating { intent.rating = .some(a.rating) }
                    if a.label != b.label { intent.label = .some(a.label) }
                    return (intent, after)
                }
                return ok && changed
            }
            scoringTail = task
            if await task.value { done += 1 }
        }
        if done > 0 { tourRecord(.rejectRest) }
        return done
    }

    /// What identifies a photo for the journal: capture time and main file
    /// size (`unknownSize` when either couldn't be read; a size of 0 counts
    /// as unknown too: `PhotoCheck.isKnown`).
    static func check(_ photo: IndexedPhoto) -> PhotoCheck {
        let main = photo.photo.mainFile
        return PhotoCheck(captureTime: photo.metadata?.captureTime,
                          imageSize: photo.unidentified ? PhotoCheck.unknownSize : main?.fingerprint.size ?? PhotoCheck.unknownSize,
                          clipID: photo.clip?.clipID)
    }

    /// The photo's image file as indexed (RAW, else HIF/JPG), which every
    /// write of its sidecar checks is still there unchanged; unknown when
    /// its size couldn't be read (then nothing is written until a reopen).
    static func mainFile(_ photo: IndexedPhoto) -> SidecarWriteQueue.MainFile {
        guard let file = photo.photo.mainFile?.fingerprint, file.size > 0 else { return .unknown }
        return .file(file)
    }

    /// The last scoring error to show (cleared when shown).
    var lastError: String?

    /// `photo`'s score as shown, without looking it up by ID.
    func score(of photo: IndexedPhoto) -> Score {
        guard case .shoot(let shoot) = screen else { return photo.score }
        return shoot.scores[photo.id] ?? photo.score
    }

    func currentScore(_ id: String) -> Score {
        guard case .shoot(let shoot) = screen else { return .none }
        return shoot.score(id)
    }

    func status(_ id: String) -> SidecarWriteQueue.Status? {
        guard case .shoot(let shoot) = screen else { return nil }
        return shoot.statuses[id]
    }

    /// The photo has a change that failed, conflicts or waits for a
    /// decision. A slow write isn't one of those: it's still running, or
    /// waits to try again.
    func photoNeedsAttention(_ id: String) -> Bool {
        switch status(id) {
        case nil, .pending?, .written?, .slow?: false
        // In its quiet first seconds only the saving glyph shows.
        case .failed(let error, _)? where error.isConnectionTrouble: listState(id) != .saving
        default: true
        }
    }

    /// A write somewhere is running too long (`.slow`, still running): the
    /// card, drive or share isn't answering, and every other write waits
    /// behind it.
    var writesStalled: Bool {
        unsettled.values.contains { if case .slow(_, running: true) = $0 { true } else { false } }
    }

    /// How every surface reads write statuses now (`SaveClassifier`).
    var saveClassifier: SaveClassifier {
        SaveClassifier(stalled: writesStalled, reconnecting: { [app] in app.reconnecting($0) },
                       quiet: { [app] in app.inQuietWindow($0) },
                       stallQuiet: app.reconnector.outages.values.contains { !$0.loud }
                           && !app.reconnector.outages.values.contains(where: \.loud))
    }

    // MARK: Save status

    /// "Saving" shows now (`SavingIndicator`: only after a second, then at
    /// least a second).
    private(set) var savingShown = false
    /// Photos saving for over a second: their tiles show it.
    private(set) var savingPhotos: Set<String> = []
    @ObservationIgnored private var savingIndicator = SavingIndicator()
    @ObservationIgnored private var savingCheck: Task<Void, Never>?
    @ObservationIgnored private var savingCheckAt: ContinuousClock.Instant?
    /// The shoot "Saving" was last worked out for.
    @ObservationIgnored private var savingFolder: URL?

    /// Brings "Saving" up to date with the open shoot, and looks again
    /// when it next could change.
    func refreshSaving() {
        var since: [String: ContinuousClock.Instant] = [:]
        var folder: URL?
        if case .shoot(var shoot) = screen {
            folder = shoot.folder
            // Only what shows as saving counts (not a photo waiting, amber,
            // or one that needs the user). One that needs the user starts
            // afresh if it's tried again (the 1 s rule).
            let classifier = saveClassifier
            var changed = false
            for (id, start) in shoot.savingSince {
                let state = shoot.statuses[id].map { classifier.state($0, at: shoot.statusLocations[id]) } ?? .saving
                if state == .saving { since[id] = start }
                if state == .needsYou { shoot.savingSince[id] = nil; changed = true }
            }
            // Back to saving with no event (another card pulled again within
            // its quiet seconds): its clock starts now, so it shows again.
            let now = app.now()
            for (id, status) in shoot.statuses where shoot.savingSince[id] == nil
                && classifier.state(status, at: shoot.statusLocations[id]) == .saving {
                shoot.savingSince[id] = now
                since[id] = now
                changed = true
            }
            if changed { screen = .shoot(shoot) }
        }
        // Another shoot: the last one's "Saving" isn't held over into it.
        if folder != savingFolder {
            savingFolder = folder
            savingIndicator = SavingIndicator()
        }
        let now = app.now()
        let shown = savingIndicator.update(oldest: since.values.min(), now: now)
        let photos = SavingIndicator.photos(since: since, now: now)
        if savingShown != shown.shows { savingShown = shown.shows }
        if savingPhotos != photos.ids { savingPhotos = photos.ids }
        let next = [shown.next, photos.next].compactMap { $0 }.min()
        guard next != savingCheckAt else { return }
        savingCheck?.cancel()
        savingCheckAt = next
        guard let next else { return }
        savingCheck = Task { [weak self] in
            try? await Task.sleep(until: next, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.savingCheckAt = nil
            self.refreshSaving()
        }
    }

    /// One photo's save state, as its tile shows it: nil when there's
    /// nothing to show (saved, or saving for under a second).
    func saveState(_ id: String) -> SaveState? {
        guard case .shoot(let shoot) = screen, let status = shoot.statuses[id] else { return nil }
        let state = saveClassifier.state(status, at: shoot.statusLocations[id])
        switch state {
        case .saved: return nil
        case .saving: return savingPhotos.contains(id) ? .saving : nil
        case .waiting, .needsYou: return state
        }
    }

    /// A grid tile's save state: its photo's, or for a collapsed burst
    /// its frames' worst. Nil: nothing to show (or not shown here).
    func tileSaveState(_ id: String, stacked: Bool) -> SaveState? {
        guard case .shoot(let shoot) = screen, !shoot.statuses.isEmpty, showsSaveStatus else { return nil }
        guard stacked, let position = shoot.positions[id], let range = shoot.bursts.range(at: position) else { return saveState(id) }
        return range.compactMap { saveState(shoot.index.photos[$0].id) }.max()
    }

    /// The open shoot's save status: its worst state and how many photos
    /// are in it. Only this shoot's photos count.
    var saveSummary: SaveSummary {
        guard case .shoot(let shoot) = screen else { return .saved }
        let classifier = saveClassifier
        let states = shoot.statuses.map { id, status in classifier.state(status, at: shoot.statusLocations[id]) }
        return SaveSummary.of(states: states,
                              earlier: shoot.strayChanges.count + shoot.unidentifiedChanges.count + shoot.waitingForUnreadable.count,
                              stopped: scoringUnavailable != nil, savingShown: savingShown, saving: savingPhotos.count)
    }

    /// The save status glyphs show: not for the demo (it says "not saved")
    /// nor a folder nothing is written in. The banner and the red ! still
    /// show any failure there.
    var showsSaveStatus: Bool {
        guard case .shoot(let shoot) = screen else { return false }
        return !isDemo && !readOnlyFolders.contains(shoot.folder.folderKey) && shoot.volume != nil
    }

    /// The unsaved banner: only when something has gone wrong (owner,
    /// 2026-12-26), never while scores are just saving (the glyph shows
    /// that). Amber while everything it counts is tried again by itself,
    /// red as soon as anything needs the user. Only this shoot's photos
    /// (owner, 2026-12-26: an open shoot shows only what belongs to it;
    /// the start screen shows every other folder's unfinished saves).
    struct Banner: Equatable {
        var state: SaveState
        var count: Int
        var text: String
    }

    var unsavedBanner: Banner? {
        guard case .shoot(let shoot) = screen else { return nil }
        let classifier = saveClassifier
        var needs = shoot.strayChanges.count + shoot.unidentifiedChanges.count + shoot.waitingForUnreadable.count
        var waiting = 0
        // What the waiting ones wait for: this shoot's saved server, or a
        // card, drive or share not answering (here, or holding every write
        // up from another folder).
        var forServer = false, forOther = false
        for (id, status) in shoot.statuses {
            let location = shoot.statusLocations[id]
            switch classifier.state(status, at: location) {
            case .needsYou: needs += 1
            case .waiting:
                waiting += 1
                let onServer = location.map { app.savedServer(of: $0.folder) != nil } ?? false
                if onServer, classifier.reconnecting(location) { forServer = true } else { forOther = true }
            case .saving, .saved: break
            }
        }
        let n = needs + waiting
        let photos = n == 1 ? "1 photo’s score" : "\(n) photos’ scores"
        if needs > 0 { return Banner(state: .needsYou, count: n, text: "\(photos) \(n == 1 ? "isn’t" : "aren’t") saved") }
        if scoringUnavailable != nil {
            return Banner(state: .needsYou, count: n, text: n == 0 ? "Scores can’t be saved on this device" : "\(photos) \(n == 1 ? "isn’t" : "aren’t") saved")
        }
        guard waiting > 0 else { return nil }
        let wait = n == 1 ? "waits" : "wait"
        if forServer, !forOther, let server = app.savedServer(of: shoot.folder)?.name {
            return Banner(state: .waiting, count: n, text: "\(photos) \(wait) for \(server), trying again by itself")
        }
        return Banner(state: .waiting, count: n, text: "\(photos) \(wait) to be saved: a card, drive or share isn’t answering")
    }

    /// Photos the unsaved banner counts (0: it doesn't show, or shows only
    /// that saving stopped on this device).
    var unsavedCount: Int { unsavedBanner?.count ?? 0 }

    /// The saved server a photo's sidecar is on, by name (nil: not on one).
    func serverName(of id: String) -> String? {
        guard case .shoot(let shoot) = screen else { return nil }
        return app.savedServer(of: shoot.statusLocations[id]?.folder ?? shoot.folder)?.name
    }

    /// A row of the list of unsaved scores: its photo's state (saving
    /// shows there at once).
    func listState(_ id: String) -> SaveState {
        guard case .shoot(let shoot) = screen, let status = shoot.statuses[id] else { return .saved }
        return saveClassifier.state(status, at: shoot.statusLocations[id])
    }

    /// The user's Retry: storage that stopped answering is looked at again
    /// now too.
    func retryUnsaved() {
        app.retryUnsaved()
    }

    func resolve(_ id: String, _ resolution: SidecarWriteQueue.Resolution) {
        guard case .shoot(let shoot) = screen, let volume = shoot.volume else { return }
        let location: SidecarLocation
        if let photo = shoot.photo(id) {
            location = shoot.sidecarLocation(of: photo.photo, on: volume)
        } else if let known = shoot.statusLocations[id] {
            location = known
        } else {
            return
        }
        Task {
            if !(await queue.resolve(location, resolution)) {
                lastError = "That choice couldn’t be applied right now (the photo is being saved, or the change couldn’t be removed from this device). Try again in a moment."
            }
        }
    }

    /// Forgets unsaved changes for photos that are no longer here.
    func discardStrayChanges() {
        guard case .shoot(let shoot) = screen else { return }
        discardEarlierChanges(shoot.strayChanges)
    }

    /// Forgets unsaved changes that can't be matched to their photo.
    func discardUnidentifiedChanges() {
        guard case .shoot(let shoot) = screen else { return }
        discardEarlierChanges(shoot.unidentifiedChanges)
    }

    /// Forgets one earlier session's change that was left for the user.
    func discardEarlierChange(_ record: PendingScore) { discardEarlierChanges([record]) }

    /// Discards each change as it's listed. One changed meanwhile (a tap in
    /// another window) stays and is listed as it is now, for the user to
    /// see before discarding it.
    private func discardEarlierChanges(_ shown: [PendingScore]) {
        guard case .shoot(let shoot) = screen else { return }
        Task {
            do {
                try await queue.discardJournalRecords(shown)
            } catch {
                lastError = "Couldn’t remove them from this device: \(error)"
            }
            // Done or stopped partway, the lists keep what's still left for
            // the user, as it is now: gone ones go, and one the queue took on
            // meanwhile shows as its photo's.
            let now = Dictionary(await queue.recordsNotTakenOn.map { ($0.location, $0) }, uniquingKeysWith: { a, _ in a })
            func update(_ list: inout [PendingScore]) { list = list.compactMap { now[$0.location] } }
            if case .shoot(var current) = screen, current.folder == shoot.folder {
                update(&current.strayChanges)
                update(&current.unidentifiedChanges)
                update(&current.waitingForUnreadable)
                screen = .shoot(current)
            }
        }
    }

    /// Every photo whose change isn't on disk yet, in any folder.
    var unsettled: [SidecarLocation: SidecarWriteQueue.Status] { app.unsettled }

    /// The folder being indexed (its own unsettled photos aren't "elsewhere").
    private var opening: URL?

    /// Unsaved changes in a folder other than the open shoot (or the one
    /// being opened).
    struct UnsavedFolder: Equatable {
        var name: String
        var count: Int
        /// Any needs the user (failed, conflict or leftover), or waits for a
        /// card, drive, share or server that isn’t answering (amber).
        var stuck: Bool
        /// Any failed: "Try again" can help.
        var failed: Bool
        /// Open in another window, which shows it and owns its choices.
        var openElsewhere = false
        /// Any needs a choice in its folder (failed, conflict or leftover),
        /// not just a card, drive or share to answer.
        var needsChoice = false
        /// Earlier sessions' changes for it, waiting for the folder to be
        /// opened or the user to discard them (not in `count`).
        var earlier: [PendingScore] = []
        /// The folder on its volume: two cards' `100MSDCF` have one name
        /// and two keys.
        var key = ""
    }

    /// Unsaved changes elsewhere, one entry per folder on its volume (two
    /// cards' `100MSDCF` stay apart).
    var unsavedElsewhere: [UnsavedFolder] {
        var open: Shoot?
        if case .shoot(let shoot) = screen { open = shoot }
        var byFolder: [SidecarLocation: UnsavedFolder] = [:]
        let classifier = saveClassifier
        for (location, status) in unsettled {
            if let open, location.volume == open.volume, open.photoID(at: location) != nil { continue }
            if let opening, SidecarLocation.sameFolder(location.folder, opening) { continue }
            let key = SidecarLocation(folder: location.folder, volume: location.volume, sidecarName: "")
            let elsewhere = app.clash(at: location.folder, excluding: self)?.kind == .shoot
            var entry = byFolder[key] ?? UnsavedFolder(name: CardText.title(location.folder), count: 0, stuck: false, failed: false,
                                                       openElsewhere: elsewhere, key: Self.folderKey(location))
            entry.count += 1
            switch classifier.state(status, at: location) {
            case .saved, .saving: break
            // Tried again by itself: keep it connected.
            case .waiting: entry.stuck = true
            case .needsYou:
                entry.stuck = true
                entry.needsChoice = true
                // Try again helps a failed save, unless another photo is
                // under the name (or wasn't checked): only opening the
                // folder again does then.
                if case .failed(let error, _) = status, error != .notTheSamePhoto { entry.failed = true }
            }
            byFolder[key] = entry
        }
        // Earlier sessions' changes for folders not open here: the open
        // shoot lists its own, and a window with the folder open does.
        for record in app.earlierRecords {
            let location = record.location
            if let open, location.volume == open.volume, open.photoID(at: location) != nil { continue }
            if let opening, SidecarLocation.sameFolder(location.folder, opening) { continue }
            let key = SidecarLocation(folder: location.folder, volume: location.volume, sidecarName: "")
            let elsewhere = app.clash(at: location.folder, excluding: self)?.kind == .shoot
            var entry = byFolder[key] ?? UnsavedFolder(name: CardText.title(location.folder), count: 0, stuck: false, failed: false,
                                                       openElsewhere: elsewhere, key: Self.folderKey(location))
            entry.earlier.append(record)
            byFolder[key] = entry
        }
        // Still saving in another window's folder: that window shows it.
        return byFolder.values.compactMap { entry in
            var entry = entry
            if entry.openElsewhere { entry.earlier = [] }
            return (entry.count > 0 && (entry.stuck || !entry.openElsewhere)) || !entry.earlier.isEmpty ? entry : nil
        }
        .sorted { ($0.name, $0.count, $0.earlier.count, $0.key) < ($1.name, $1.count, $1.earlier.count, $1.key) }
    }

    /// A folder on its volume, as text (an entry's `key`).
    static func folderKey(_ location: SidecarLocation) -> String {
        // The volume and the folder's identity on it.
        String(describing: location.folderKey)
    }

    /// Discards earlier sessions' changes listed for other folders, each
    /// as shown (one changed since stays, listed as it is now).
    func discardEarlierElsewhere(_ shown: [PendingScore]) {
        Task {
            do {
                try await app.discardEarlier(shown)
            } catch {
                lastError = "Couldn’t remove them from this device: \(error)"
            }
        }
    }

    /// Photos elsewhere that are stuck (waiting or needing the user).
    var stuckElsewhere: Int { unsavedElsewhere.filter(\.stuck).reduce(0) { $0 + $1.count } }

    // MARK: Closing while saving

    /// Close shoot while its scores are still saving (owner, 2026-12-26):
    /// `asking` shows the count with Close when saved / Close now / Cancel;
    /// `whenSaved` closes by itself once nothing is left. `needsYou`: how
    /// many needed the user when it was asked, so a new failure keeps the
    /// shoot open (its banner turns red) instead of closing over it.
    enum ClosePrompt: Equatable {
        case asking(needsYou: Int)
        case whenSaved(needsYou: Int)

        var needsYou: Int {
            switch self { case .asking(let n), .whenSaved(let n): n }
        }
    }

    private(set) var closePrompt: ClosePrompt?

    /// This shoot's photos by save state (each photo once; earlier
    /// sessions' changes count as needing the user).
    var saveCounts: (saving: Int, waiting: Int, needsYou: Int) {
        guard case .shoot(let shoot) = screen else { return (0, 0, 0) }
        let classifier = saveClassifier
        var counts = (saving: 0, waiting: 0,
                      needsYou: shoot.strayChanges.count + shoot.unidentifiedChanges.count + shoot.waitingForUnreadable.count)
        for (id, status) in shoot.statuses {
            switch classifier.state(status, at: shoot.statusLocations[id]) {
            case .saving: counts.saving += 1
            case .waiting: counts.waiting += 1
            case .needsYou: counts.needsYou += 1
            case .saved: break
            }
        }
        return counts
    }

    /// Scores of this shoot still to be saved by themselves: saving or
    /// waiting for a card, drive or server to answer (the close prompt's count).
    var savesLeft: Int {
        let counts = saveCounts
        return counts.saving + counts.waiting
    }

    /// The Close shoot button. Asks first while a score has been saving for
    /// over a second (as "Saving" shows; a quick save never asks) or waits
    /// for a card, drive or server. Closing never drops a save: the queue
    /// finishes it, and anything left is listed on the start screen.
    func requestClose() async {
        guard closePrompt == nil else { return }
        let mine = generation
        // A tap already made is saved on the device first (its write is
        // counted once the queue reports it, a moment later).
        _ = await scoringTail?.value
        // Meanwhile the shoot closed, or the viewer or Export opened (a tile
        // tapped right after Close): nothing to close from here.
        guard generation == mine, case .shoot = screen, viewer == nil, export == nil, closePrompt == nil else { return }
        refreshSaving()
        let counts = saveCounts
        guard showsSaveStatus, !savingPhotos.isEmpty || counts.waiting > 0 else { return close() }
        closePrompt = .asking(needsYou: counts.needsYou)
    }

    /// Close when saved: the prompt stays, counting down, and the shoot
    /// closes by itself once nothing is left.
    func closeWhenSaved() {
        guard let prompt = closePrompt else { return }
        closePrompt = .whenSaved(needsYou: prompt.needsYou)
        closeIfSaved()
    }

    func closeNow() {
        closePrompt = nil
        close()
    }

    func cancelClose() { closePrompt = nil }

    /// While the prompt shows: closes once nothing is left to save; stays
    /// open (prompt gone, the banner red) if a save failed meanwhile.
    /// After each queue event, and when the count changes otherwise (a
    /// server's retries end).
    func closeIfSaved() {
        guard let prompt = closePrompt else { return }
        let counts = saveCounts
        if counts.needsYou > prompt.needsYou {
            closePrompt = nil
        } else if counts.saving + counts.waiting == 0 {
            closeNow()
        } else if counts.needsYou < prompt.needsYou {
            // One settled (Retry, Discard): a later failure is still new.
            switch prompt {
            case .asking: closePrompt = .asking(needsYou: counts.needsYou)
            case .whenSaved: closePrompt = .whenSaved(needsYou: counts.needsYou)
            }
        }
    }

    /// A card was named, maybe the one open here.
    func cardNamesChanged() {
        guard givenName == nil else { return }
        switch screen {
        case .shoot(var shoot):
            let name = FolderName.of(shoot.folder)
            guard shoot.folderName != name else { return }
            shoot.folderName = name
            screen = .shoot(shoot)
        case .indexing(var state):
            guard let opening, state.folderName != FolderName.of(opening) else { return }
            state.folderName = FolderName.of(opening)
            screen = .indexing(state)
        case .start: break
        }
    }

    /// A queue event (`AppModel` already noted it in `unsettled`).
    func handle(_ event: SidecarWriteQueue.Event) {
        // A write elsewhere may have held this shoot's (stalled) or let them go.
        defer { closeIfSaved() }
        // A write anywhere that isn't answering holds this folder's too.
        if let export, export.writesStalled != writesStalled { export.writesStalled = writesStalled }
        // The same folder at any path it was known by (a share the Files
        // app reconnected comes back under another one).
        guard case .shoot(var shoot) = screen, event.location.volume == shoot.volume,
              let id = shoot.photoID(at: event.location) else { return }
        Self.apply(event, to: id, in: &shoot, now: app.now())
        screen = .shoot(shoot)
        refreshSaving()
        if let export {
            let state = Self.exportScores(export.photos, in: shoot)
            // Pending or slow: nothing on disk changed yet (and Export waits
            // while saving); anything else may have changed a sidecar.
            let unchanged = switch event.status {
            case .pending, .slow: true
            default: false
            }
            export.scoresChanged(scores: state.scores, unsaved: state.unsaved, saving: state.saving, sidecarWritten: !unchanged)
        }
    }

    /// The shown score is the photo's pending changes over what the queue
    /// knows to be on disk.
    static func apply(_ event: SidecarWriteQueue.Event, to id: String, in shoot: inout Shoot, now: ContinuousClock.Instant) {
        shoot.scores[id] = event.pending.applied(to: event.baseline).score
        // On its way: from the first change until written, through a write
        // that runs long or fails for want of a connection (the quiet 30 s
        // show it as saving), so it never restarts with each try.
        let onItsWay = switch event.status {
        case .pending, .slow: true
        case .failed(let error, _): error.isConnectionTrouble
        case .written, .changedElsewhere, .leftover: false
        }
        if onItsWay {
            if shoot.savingSince[id] == nil { shoot.savingSince[id] = now }
        } else {
            shoot.savingSince[id] = nil
        }
        if case .written = event.status {
            shoot.statuses[id] = nil
            shoot.pending[id] = nil
            shoot.statusLocations[id] = nil
        } else {
            shoot.statuses[id] = event.status
            shoot.pending[id] = event.pending
            shoot.statusLocations[id] = event.location
        }
    }

    static func message(for error: any Error, folderName: String, location: FolderLocation) -> String {
        switch error {
        case IndexError.noPhotos:
            if location.kind == .networkShare {
                return "No photos or videos found in \(folderName). On a NAS this usually means the share needs file IDs: set “fruit:zero_file_id = no” in the server’s SMB settings."
            }
            return "No photos or videos found in \(folderName)."
        case IndexError.noPhotosOnCard:
            if location.kind == .networkShare { return message(for: IndexError.noPhotos, folderName: folderName, location: location) }
            return "No photos or videos on \(folderName) yet."
        case IndexError.phonePhotos:
            return "\(folderName) holds a phone’s photos, not a camera’s. Open one of the folders in DCIM."
        case IndexError.cannotList(let e):
            if let words = serverWords(e.code) { return "Couldn’t open \(folderName): \(words)" }
            return "Couldn’t open \(folderName): \(String(cString: strerror(e.code)))."
        default:
            return "Couldn’t open \(folderName)."
        }
    }
}

extension WindowModel {
    /// A saved server's own failures, in words (nil for any other).
    static func serverWords(_ code: Int32) -> String? {
        switch code {
        case ENEEDAUTH, EAUTH: "the server needs its password. Open Servers and sign in."
        case EHOSTDOWN: "the server can’t be reached right now. Try again in a moment."
        case ENODEV: "this isn’t the same server as before, or it isn’t saved any more. Check it in Servers."
        default: nil
        }
    }
}

/// Passes on at most ~10 progress updates a second, plus the first and last.
final class ProgressThrottle: Sendable {
    private let send: @Sendable (IndexProgress) -> Void
    private let last = Mutex<Double>(0)

    init(_ send: @escaping @Sendable (IndexProgress) -> Void) { self.send = send }

    func report(_ progress: IndexProgress) {
        let now = ProcessInfo.processInfo.systemUptime
        let due = last.withLock { last -> Bool in
            guard progress.done == 0 || progress.done == progress.total || now - last >= 0.1 else { return false }
            last = now
            return true
        }
        if due { send(progress) }
    }
}

extension WindowModel: ExportClaims {
    func claimExportTarget(_ target: URL) -> String? {
        app.claim(target, .exportTarget, for: self).map { Self.inUse(FolderName.of(target), $0) }
    }

    func exportTargetInUse(_ target: URL) async -> String? {
        await sameFolderClaimedEarlier(target, .exportTarget).map { Self.inUse(FolderName.of(target), $0) }
    }

    func releaseExportTarget() { app.release(.exportTarget, for: self) }

    var photosBusyElsewhere: Bool { app.addingToPhotos != nil && app.addingToPhotos != ObjectIdentifier(self) }
    func beginAddingToPhotos() -> Bool { app.beginAddingToPhotos(for: self) }
    func endAddingToPhotos() { app.endAddingToPhotos(for: self) }
}
