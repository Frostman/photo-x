import Foundation
import Network
import Observation
import PhotoXDemo
import PhotoXExport
import PhotoXFiles
import PhotoXSidecar
import UIKit
import Synchronization

/// What every window shares: the sidecar write queue and its journal (one
/// queue for the app, so writes stay serialized per photo), settings, Labs,
/// the card test, what Photos export sent, and the unsaved changes in every
/// folder. What a window shows lives in its `WindowModel`.
@MainActor @Observable
final class AppModel {
    let defaults: UserDefaults
    let fileSystem: any FileSystem
    let writeFS: any SidecarFileSystem
    let exportFS: any ExportFileSystem
    let queue: SidecarWriteQueue
    /// Set when the journal of unsaved scores can't be opened, or stops
    /// saving during the session: then nothing is scored (a change must be
    /// saved on the device before it's written). Lasts until a restart.
    private(set) var scoringUnavailable: String?
    let settings: AppSettings
    /// The start screen's "New to PhotoX?" card is done with: dismissed,
    /// the demo started or a folder opened. It shows once to everyone,
    /// existing users too (the key is new with it).
    var demoCardDone: Bool {
        didSet { if demoCardDone != oldValue { defaults.set(demoCardDone, forKey: Self.demoCardKey) } }
    }
    static let demoCardKey = "demoCardDone"
    /// Snow on the start screen and the holiday icon, in season.
    let holiday: HolidayModel
    /// Benchmarks, checks and every folder open's time.
    let labs: LabsModel
    /// The user's names for cards and drives.
    let cardNames: CardNames
    /// Clips play with sound: the user's choice, until PhotoX quits.
    var clipSoundOn = false
    /// The picked folder that grants access to each sidecar's folder.
    @ObservationIgnored let access = FolderAccess()
    /// Labs' card test (Dangerous section).
    let cardTest: CardTestModel
    /// Servers: the saved list (with passwords in the Keychain), and the
    /// connections the file system uses for their folders.
    let serverStore: ServerStore
    let servers: SMBServers
    /// Saved servers that wait for the user to sign in (no password this
    /// launch, or it was refused): their rows say "Password needed".
    var passwordNeeded: Set<UUID> = []
    /// Each saved server's speed-test record (see `speedTestStore`).
    @ObservationIgnored var speedTestStores: [UUID: SpeedTestRecordStore] = [:]
    /// Servers with a speed test or its cleanup under way (one at a time
    /// per server, whichever window started it).
    var speedTestsRunning: Set<UUID> = []
    /// Storage that stopped answering, looked at again by itself; its
    /// scores are tried again once it answers (observed: while it's being
    /// reconnected, they show as waiting, not as needing the user).
    let reconnector: Reconnector
    /// What Photos export adds to Photos, and what it noted it added.
    let photosLibrary: any PhotosLibrary
    let photosAlbums: any PhotosAlbums
    let photosRecord: PhotosRecord
    /// Grid column counts the user pinched to, by screen and orientation
    /// (`GridColumns.Place.key`).
    private(set) var columnCounts: [String: Int]
    /// Folders nothing may be written in: test fixtures opened by path
    /// (e.g. the repo's local sample shoot).
    var readOnlyFolders: Set<String> = []
    /// Every photo whose change isn't on disk yet, in any folder: a shoot
    /// closed with a write still going (or failed) stays visible here.
    private(set) var unsettled: [SidecarLocation: SidecarWriteQueue.Status] = [:]
    /// The same, by storage (each event looks only at its own).
    @ObservationIgnored private var unsettledByStorage: [StorageKey: [SidecarLocation: SidecarWriteQueue.Status]] = [:]

    /// The windows, told about the queue's events for their folders.
    @ObservationIgnored private var windows: [WeakWindow] = []
    /// Each window's model by its scene session ID, kept while the window
    /// exists (also while iPadOS has set it aside).
    @ObservationIgnored private var sceneWindows: [String: WindowModel] = [:]

    /// `fileSystem`, `writeFS`, `exportFS`: nil, the app's own (files, and
    /// saved servers' folders through `servers`).
    init(fileSystem: (any FileSystem)? = nil, writeFS: (any SidecarFileSystem)? = nil,
         exportFS: (any ExportFileSystem)? = nil,
         photosLibrary: any PhotosLibrary = PhotoKitLibrary(), photosAlbums: any PhotosAlbums = PhotoKitLibrary(),
         photosRecordURL: URL = ExportModel.recordURL, journalURL: URL = AppModel.defaultJournalURL, labsURL: URL? = LabsModel.defaultHistoryURL,
         cardTestURL: URL? = CardTestModel.defaultURL, serversURL: URL? = ServerStore.defaultURL,
         passwords: ServerPasswords = ServerPasswords(), defaults: UserDefaults = .standard,
         today: @escaping () -> Date = Date.init, switchesIcon: Bool = !AppModel.inUnitTests,
         slowWritesAfter: Duration = .seconds(10), reconnectQuiet: Duration = Reconnector.quiet) {
        serverStore = ServerStore(url: serversURL)
        servers = SMBServers(passwords: passwords)
        servers.update(serverStore.servers)
        serverStore.onChange = { [servers] in servers.update($0) }
        FolderDetailsReader.savedServer = { [serverStore] in serverStore.server($0) }
        let own = AppFileSystem(servers: servers)
        let fileSystem = fileSystem ?? own, writeFS = writeFS ?? own, exportFS = exportFS ?? own
        self.fileSystem = fileSystem
        labs = LabsModel(historyURL: labsURL)
        cardTest = CardTestModel(url: cardTestURL)
        self.writeFS = writeFS
        self.exportFS = exportFS
        self.photosLibrary = photosLibrary
        self.photosAlbums = photosAlbums
        photosRecord = PhotosRecord(url: photosRecordURL)
        self.defaults = defaults
        settings = AppSettings(defaults: defaults)
        cardNames = CardNames(defaults: defaults)
        demoCardDone = defaults.bool(forKey: Self.demoCardKey)
        holiday = HolidayModel(defaults: defaults, today: today, switchesIcon: switchesIcon)
        columnCounts = defaults.dictionary(forKey: Self.gridColumnsKey) as? [String: Int] ?? [:]
        // Saved by window width before 0.466; not used any more.
        defaults.removeObject(forKey: "grid.columns")
        // Labs → Direct SMB is gone (Servers replaced it): forget its
        // form, read setting and saved results.
        if !Self.inUnitTests { Self.forgetDirectSMBPrototype(defaults: defaults) }
        let journal: PendingScoresJournal
        do {
            journal = try PendingScoresJournal(url: journalURL)
        } catch {
            // Every change is refused (as rating is off): none is made that
            // couldn't be kept.
            journal = .refusing(error)
            scoringUnavailable = "Scores can’t be saved on this device right now (\(error)). Rating is off."
        }
        queue = SidecarWriteQueue(fs: writeFS, host: AppQueueHost(access: access), journal: journal, slowAfter: slowWritesAfter)
        let servers = servers, access = access
        reconnector = Reconnector(quiet: reconnectQuiet, probe: { key, folder in
            switch key {
            case .server: await Self.probeServer(servers, folder: folder)
            case .volume(let volume): await LocalProbe.look(writeFS, folder: folder, volume: volume, access: access.root(of: folder))
            }
        }, known: { key in
            // Another server answers at the address: red at once.
            if case .server(let id) = key, servers.isNotTheSame(id) { .needsUser } else { nil }
        })
        let events = queue.events
        Task { [weak self] in
            for await event in events { self?.handle(event) }
        }
        // What connections to saved servers find shows in the list.
        servers.onConnection = { [weak self] id, report in
            Task { @MainActor in self?.serverConnected(id, report) }
        }
        // Demo runs an earlier launch didn't end (it quit mid-demo); then
        // what earlier sessions left unsaved elsewhere.
        Task { [weak self] in
            await self?.endLeftoverDemos()
            await self?.refreshEarlier()
        }
        // Window life, from the scenes themselves (works for every window,
        // whatever an earlier version saved for it).
        let center = NotificationCenter.default
        sceneObservers = [
            center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] note in
                let scene = note.object as? UIScene
                MainActor.assumeIsolated {
                    guard let id = scene?.session.persistentIdentifier else { return }
                    self?.windowDisconnected(id)
                }
            },
            // Back from the background: server connections are made again,
            // and ratings waiting for a server are tried again.
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.serversBackInForeground() }
            },
            center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] note in
                let scene = note.object as? UIScene
                MainActor.assumeIsolated {
                    guard let id = scene?.session.persistentIdentifier else { return }
                    self?.windowInBackground(id)
                }
            },
        ]
        // The network changed (Wi-Fi back, another network): saved servers and
        // Files shares that stopped answering are looked at again now.
        reconnector.retry = { [weak self] key in self?.retryReconnected(key) }
        if !Self.inUnitTests {
            network.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor in self?.networkChanged() }
            }
            network.start(queue: DispatchQueue(label: "photox.network", qos: .utility))
        }
    }

    @ObservationIgnored private var sceneObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private let network = NWPathMonitor()

    /// Storage answered again: its scores that failed for want of a
    /// connection are tried again (not one that can't succeed, a locked
    /// card: that stays red rather than blinking amber at each look).
    private func retryReconnected(_ key: StorageKey) {
        let targets = Set((unsettledByStorage[key] ?? [:]).compactMap { location, status in
            if case .failed(let error, _) = status, error.isConnectionTrouble { location } else { nil }
        })
        guard !targets.isEmpty else { return }
        Task { await queue.retryWaiting { targets.contains($0) } }
    }

    private func networkChanged() {
        reconnector.tryAll { key in
            switch key {
            case .server: true
            case .volume(let volume): volume.kind == .shareSource
            }
        }
    }

    /// This process hosts unit tests: nothing there may change the app icon.
    nonisolated static var inUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// What Labs → Direct SMB (a prototype Servers replaced) kept on the
    /// device: its form (no password: that was never saved), its read
    /// setting, and its results and unfinished-benchmark record in
    /// `folder` (Application Support/PhotoX).
    static func forgetDirectSMBPrototype(defaults: UserDefaults,
                                         folder: URL = URL.applicationSupportDirectory.appending(path: "PhotoX")) {
        defaults.removeObject(forKey: "labs.directSMB")
        defaults.removeObject(forKey: "labs.directSMB.readPlan")
        for name in ["smb-transfer.json", "smb-transfer-record.json"] {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    // MARK: Demo

    /// Demo runs a window has started and not yet ended: the launch
    /// cleanup leaves them alone.
    @ObservationIgnored private var liveDemos: Set<URL> = []

    /// A new demo run's folder, registered as live.
    func beginDemo() -> URL {
        let session = DemoStore.newSessionURL()
        liveDemos.insert(session)
        return session
    }

    /// Ends a demo run (D7: the demo says "not saved", so End throws its
    /// changes away without asking): the queue and the journal forget its
    /// folder, then its copy of the shoot is deleted. A write already
    /// running there (the app's own storage: milliseconds) is let finish
    /// first. If the journal can't be updated, the copy stays and the next
    /// launch tries again. A last pass after the delete catches a tap that
    /// was still on its way to the queue.
    func endDemo(_ session: URL) async {
        defer { liveDemos.remove(session) }
        guard DemoStore.isSession(session) else { return }
        var gone = false
        for _ in 0 ..< 50 {
            do {
                gone = try await queue.discardFolder(session)
            } catch {
                return
            }
            if gone { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard gone else { return }
        await BlockingIO.run { DemoStore.remove(session) }
        try? await Task.sleep(for: .milliseconds(500))
        _ = try? await queue.discardFolder(session)
    }

    /// Demo runs no window has open: copies on disk, and journal records
    /// whose copy is already gone (the system can empty the temp folder).
    private func endLeftoverDemos() async {
        let onDisk = await BlockingIO.run { DemoStore.sessionsOnDisk() }
        let journaled = await queue.journaledFolders
        var seen: Set<String> = []
        let live = Set(liveDemos.map(DemoShoot.canonicalPath))
        for url in Array(journaled) + onDisk where DemoStore.isSession(url) && seen.insert(DemoShoot.canonicalPath(url)).inserted {
            guard !live.contains(DemoShoot.canonicalPath(url)) else { continue }
            await endDemo(url)
        }
    }

    static var defaultJournalURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoX/pending-scores.log")
    }

    // MARK: Windows

    private struct WeakWindow {
        weak var window: WindowModel?
    }

    /// Names a card (`CardNames.set`), and the shoots open from it or from
    /// the card that had the name.
    func nameCard(_ id: String, _ name: String) {
        cardNames.set(name, for: id)
        for entry in windows { entry.window?.cardNamesChanged() }
    }

    func add(_ window: WindowModel) {
        windows.removeAll { $0.window == nil }
        windows.append(WeakWindow(window: window))
    }

    /// The model of the window with scene session `id` (made on first use;
    /// a closed window's ID gets a model that isn't kept).
    func window(for id: String) -> WindowModel {
        if let window = sceneWindows[id] { return window }
        let window = WindowModel(app: self)
        guard !discarded.contains(id) else { return window }
        window.sceneID = id
        sceneWindows[id] = window
        return window
    }

    /// Windows closed for good this run.
    @ObservationIgnored private var discarded: Set<String> = []

    /// The window was closed for good: its export stops, its shoot closes
    /// and its folder is let go. Unsaved scores stay in the queue and journal.
    func discardWindow(_ id: String) {
        discarded.insert(id)
        guard let window = sceneWindows.removeValue(forKey: id) else { return }
        Task { await window.closeForGood() }
    }

    /// iPadOS set the window aside to save memory (it may come back): its
    /// decoded images and grid thumbnails go.
    func windowDisconnected(_ id: String) {
        sceneWindows[id]?.dropCaches(thumbnails: true)
    }

    /// The window went out of sight (not just behind another): its viewer
    /// keeps only the photo on screen, so windows in front have the memory.
    /// Grid thumbnails stay (a trip to another app shouldn't redo the grid).
    func windowInBackground(_ id: String) {
        sceneWindows[id]?.dropCaches(thumbnails: false)
    }

    // MARK: One window per folder, one export per target

    /// What a window holds a folder for.
    enum ClaimKind {
        /// Open (or being opened) as the window's shoot.
        case shoot
        /// The target of the window's Export page.
        case exportTarget
    }

    /// Who holds a folder another claim asked for.
    struct Clash {
        let window: WindowModel
        let kind: ClaimKind
    }

    private struct FolderClaim {
        weak var window: WindowModel?
        var kind: ClaimKind
        /// The folder itself, then the folders inside it that its shoot
        /// keeps sidecars in: each belongs to one window.
        var folders: [URL]
        var paths: [String]
        /// Earlier claims win a clash found later (the same folder by
        /// another path).
        var order: Int
    }

    // Observed: banners say when a folder is open in another window.
    private var folderClaims: [FolderClaim] = []
    @ObservationIgnored private var claims = 0

    /// Claims `folder` for `window` as `kind` (dropping the window's earlier
    /// claim of that kind). Returns who holds it already: another window,
    /// for its shoot or its export. The window's own shoot doesn't clash
    /// with its export target (Export refuses its own folder itself).
    func claim(_ folder: URL, _ kind: ClaimKind, for window: WindowModel) -> Clash? {
        folderClaims.removeAll { $0.window == nil }
        let path = folder.folderKey
        if let held = folderClaims.first(where: { $0.paths.contains(path) && $0.window !== window }), let holder = held.window {
            return Clash(window: holder, kind: held.kind)
        }
        release(kind, for: window)
        claims += 1
        folderClaims.append(FolderClaim(window: window, kind: kind, folders: [folder], paths: [path], order: claims))
        return nil
    }

    /// Adds `folders`, inside the folder `window` claimed for its shoot, to
    /// that claim. Returns who holds one of them already (then nothing is
    /// added): two windows must never write the same sidecars.
    func claimInside(_ folders: [URL], for window: WindowModel) -> Clash? {
        let paths = folders.map(\.folderKey)
        if let held = folderClaims.first(where: { $0.window !== window && !Set($0.paths).isDisjoint(with: paths) }), let holder = held.window {
            return Clash(window: holder, kind: held.kind)
        }
        guard let i = folderClaims.firstIndex(where: { $0.window === window && $0.kind == .shoot }) else { return nil }
        for (folder, path) in zip(folders, paths) where !folderClaims[i].paths.contains(path) {
            folderClaims[i].folders.append(folder)
            folderClaims[i].paths.append(path)
        }
        return nil
    }

    func release(_ kind: ClaimKind, for window: WindowModel) {
        folderClaims.removeAll { ($0.window === window && $0.kind == kind) || $0.window == nil }
    }

    /// Folders other windows claimed (for anything) before `window` claimed
    /// its folder as `kind`.
    func foldersClaimed(before window: WindowModel, _ kind: ClaimKind) -> [URL] {
        guard let mine = folderClaims.first(where: { $0.window === window && $0.kind == kind }) else { return [] }
        return folderClaims.filter { $0.window != nil && $0.window !== window && $0.order < mine.order }.flatMap(\.folders)
    }

    /// Folders the other windows hold for anything.
    func foldersClaimed(besides window: WindowModel) -> [URL] {
        folderClaims.filter { $0.window != nil && $0.window !== window }.flatMap(\.folders)
    }

    /// Who holds `folder` (by its claimed path), other than `window`.
    func clash(at folder: URL, excluding window: WindowModel?) -> Clash? {
        let path = folder.folderKey
        guard let held = folderClaims.first(where: { $0.paths.contains(path) && $0.window != nil && $0.window !== window }),
              let holder = held.window else { return nil }
        return Clash(window: holder, kind: held.kind)
    }

    /// The window holding `folder` for anything, if any.
    func holder(of folder: URL) -> WindowModel? { clash(at: folder, excluding: nil)?.window }

    /// A folder a window holds, and what for.
    struct FolderUse {
        let folder: URL
        let kind: ClaimKind
        let window: WindowModel
    }

    /// Every folder the windows hold that `matches` picks, oldest claim first.
    func folderUses(where matches: (URL) -> Bool) -> [FolderUse] {
        folderClaims.sorted { $0.order < $1.order }.compactMap { claim in
            guard let window = claim.window, let folder = claim.folders.first, matches(folder) else { return nil }
            return FolderUse(folder: folder, kind: claim.kind, window: window)
        }
    }

    // MARK: Photos, one export at a time

    /// The window adding photos to Photos now (one at a time in the app:
    /// the record of what was sent is one file, and Photos one library).
    private(set) var addingToPhotos: ObjectIdentifier?

    /// Takes Photos for `window`; false when another window has it.
    func beginAddingToPhotos(for window: WindowModel) -> Bool {
        let id = ObjectIdentifier(window)
        guard addingToPhotos == nil || addingToPhotos == id else { return false }
        addingToPhotos = id
        return true
    }

    func endAddingToPhotos(for window: WindowModel) {
        if addingToPhotos == ObjectIdentifier(window) { addingToPhotos = nil }
    }

    private func handle(_ event: SidecarWriteQueue.Event) {
        // Removed first: a key for the same sidecar at its folder's older
        // path (a reconnected share) gives way to the path it's at now.
        unsettled[event.location] = nil
        if case .written = event.status {} else { unsettled[event.location] = event.status }
        // Its storage stopped answering, or is all saved again.
        let key = StorageKey(event.location)
        var mine = unsettledByStorage.removeValue(forKey: key) ?? [:]
        mine[event.location] = nil
        if case .written = event.status {} else { mine[event.location] = event.status }
        if !mine.isEmpty { unsettledByStorage[key] = mine }
        reconnector.noted(event.status, at: event.location, on: key, unsettled: mine)
        for entry in windows { entry.window?.handle(event) }
        // The journal can stop saving inside the queue's own work, where
        // nothing is thrown to a tap; and earlier records may have been
        // taken on or settled. One look at a time, however many events.
        afterEvents()
    }

    @ObservationIgnored private var afterEventsDue = false
    @ObservationIgnored private var afterEventsRunning = false

    /// Re-reads, once events stop arriving for a moment's work, what the
    /// queue doesn't announce: earlier records and the journal's refusal.
    private func afterEvents() {
        afterEventsDue = true
        guard !afterEventsRunning else { return }
        afterEventsRunning = true
        Task { [weak self] in
            while let self, self.afterEventsDue {
                self.afterEventsDue = false
                await self.noteJournalRefusal()
                await self.refreshEarlier()
            }
            self?.afterEventsRunning = false
        }
    }

    /// Earlier sessions' unsaved changes no photo the queue holds is for
    /// (folders not opened since, and those left for the user), demo runs
    /// left out: the start screen lists them with Discard. Re-read after
    /// events, opens and discards (nothing signals a change by itself).
    private(set) var earlierRecords: [PendingScore] = []
    /// Each read's number: an older read that lands after a newer one is
    /// dropped.
    @ObservationIgnored private var earlierReads = 0

    func refreshEarlier() async {
        earlierReads += 1
        let mine = earlierReads
        let records = await queue.recordsNotTakenOn.filter { !DemoStore.isSession($0.location.folder) }
        guard mine == earlierReads else { return }
        if records != earlierRecords { earlierRecords = records }
    }

    /// Discards earlier changes, each as shown (one changed since stays).
    func discardEarlier(_ shown: [PendingScore]) async throws(PendingScoresJournal.Failure) {
        do {
            try await queue.discardJournalRecords(shown)
        } catch {
            await refreshEarlier()
            throw error
        }
        await refreshEarlier()
    }

    /// Saving stopped on this device (the journal): every window says so
    /// and rating is off, until PhotoX restarts.
    func noteJournalRefusal() async {
        guard scoringUnavailable == nil, let refusal = await queue.journalRefusal else { return }
        scoringUnavailable = refusal.stopped ? "\(refusal). Rating is off."
            : "Scores can’t be saved on this device right now (\(refusal)). Rating is off."
    }

    /// Now, for the save status's timing (tests set their own).
    @ObservationIgnored var now: @Sendable () -> ContinuousClock.Instant = { .now }

    /// The user's Try again: every failed save is tried again, and storage
    /// that stopped answering is looked at again now.
    func retryUnsaved() {
        Task { await queue.retryWaiting() }
        reconnector.tryAll()
    }

    // MARK: Grid columns

    static let gridColumnsKey = "grid.columnsByPlace"

    func gridColumns(for place: GridColumns.Place) -> Int {
        columnCounts[place.key] ?? place.defaultCount
    }

    func setGridColumns(_ count: Int, for place: GridColumns.Place) {
        let clamped = min(max(count, GridColumns.range.lowerBound), GridColumns.range.upperBound)
        // The default isn't saved, so a later change of default applies.
        columnCounts[place.key] = clamped == place.defaultCount ? nil : clamped
        defaults.set(columnCounts, forKey: Self.gridColumnsKey)
    }

    /// Back to the default for every screen and orientation.
    func resetAllGridColumns() {
        columnCounts = [:]
        defaults.removeObject(forKey: Self.gridColumnsKey)
    }
}

/// Folder access and background time for the write queue.
final class AppQueueHost: SidecarQueueHost {
    private struct State {
        var task = UIBackgroundTaskIdentifier.invalid
        /// Folders with writes to do, and the picked folder whose access
        /// `startAccessingSecurityScopedResource` granted for each.
        var started: [URL: URL] = [:]
    }

    private let state = Mutex(State())
    private let access: FolderAccess

    init(access: FolderAccess = FolderAccess()) { self.access = access }

    func beginAccess(to folder: URL) {
        let root = access.root(of: folder)
        // A saved server's folder needs no access grant.
        if root.isFileURL, root.startAccessingSecurityScopedResource() {
            state.withLock { $0.started[folder] = root }
        }
    }

    func endAccess(to folder: URL) {
        state.withLock { $0.started.removeValue(forKey: folder) }?.stopAccessingSecurityScopedResource()
    }

    // Begin and end hop to the main queue, which runs them in the order the
    // queue called them (two separate Tasks needn't: an end could then close
    // the next drain's background time).
    func beginBackgroundWork() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let id = UIApplication.shared.beginBackgroundTask(withName: "Saving scores") { [weak self] in
                    // Called on the main thread: end the task before returning.
                    MainActor.assumeIsolated { self?.end() }
                }
                let previous = self.state.withLock { s in let was = s.task; s.task = id; return was }
                if previous != .invalid { UIApplication.shared.endBackgroundTask(previous) }
            }
        }
    }

    func endBackgroundWork() {
        // Held strongly: a host released right after a drain still ends
        // the background time it began.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.end() }
        }
    }

    @MainActor private func end() {
        let id = state.withLock { s in let was = s.task; s.task = .invalid; return was }
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
}
