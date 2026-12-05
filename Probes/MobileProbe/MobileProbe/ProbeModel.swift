import BackgroundTasks
import Foundation
import Observation
import UIKit

/// One per app (held by `PhotoXProbeApp`), so a second iPad window shares
/// the same store and can't start parallel work.
///
/// At most ONE activity touches a drive at a time: a test run, or a reopen
/// check (which may continue into waiting for the drive to come back).
/// Close stops that activity and waits for it; "safe to unplug" is shown
/// only when there is no activity at all.
@MainActor
@Observable
final class ProbeModel {
    private let store = FolderStore()
    let golden = Golden.loadBundled()

    private(set) var folders: [SavedFolder] = []
    private(set) var reopenChecks: [ReopenCheck] = []
    /// Folders whose "Write XMP" switch is on.
    private(set) var writable: Set<UUID> = []
    /// Last XMP test (kept in the app's storage) and the last viewer
    /// session's XMP writes, for the report.
    private(set) var xmpTest: XMPTest.Stored? = XMPTest.load()
    private(set) var lastViewerXMP: XMPViewerWrites?
    /// Last "Diagnose folder" result, for the report.
    private(set) var lastDiagnostics: FolderDiagnostics?
    /// Viewer ratings that couldn't be written (kept in the app's storage).
    private(set) var unsaved: [XMPUnsaved] = XMPUnsaved.load()
    /// An XMP test that didn't finish: its test ratings may still be on the card.
    private(set) var xmpInterrupted: XMPTest.Marker? = XMPTest.loadMarker()
    private(set) var lastReport: ProbeReport?
    private(set) var copied = false
    private(set) var driveEvents: [DriveEvent] = []
    /// Open viewers (M2), keyed by a per-viewer id; each holds its folder
    /// open until Done or Close, and "safe to unplug" waits for all of them.
    /// `windowOf` says which window shows each one ("Show here" changes
    /// only that).
    private(set) var viewers: [UUID: ViewerSession] = [:]
    private var viewerTasks: [UUID: (task: Task<Void, Never>, cancel: CancelFlag)] = [:]
    private var windowOf: [UUID: UUID] = [:]
    /// Saved folder open in each viewer (a folder in one viewer at a time).
    private var viewerFolders: [UUID: UUID] = [:]
    private var viewerStatus: [UUID: String] = [:]
    private(set) var closingViewers: Set<UUID> = []
    /// Unsaved-ratings and flush notes from viewers closed while others
    /// stay open, kept in the outcome until every viewer is closed.
    private var viewerNotes: [String] = []
    /// The window used when none is given (tests, single-window callers).
    nonisolated static let mainWindow = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    /// Last viewer session, for the report.
    private(set) var lastViewer: ViewerSummary?
    /// Last finished M1 run, kept so later reports (viewer, reopen) still
    /// include it.
    private var lastRun: RunResult?
    /// Last one-click benchmark; dropped by a later plain run or viewer
    /// session, so a report never mixes it with newer numbers.
    private var lastBenchmark: QuickBenchmark?

    /// What the current activity is doing (progress text), or nil when idle.
    private(set) var activityStatus: String?
    /// Result line of the last finished activity, shown before the idle text.
    private(set) var lastOutcome: String?
    private(set) var closing = false

    private var activity: Task<Void, Never>?
    private var activityCancel: CancelFlag?
    /// Runs since launch. Run 2+ on the same mounted card can be served
    /// partly from iOS's file cache; the report shows the run number.
    private var runsThisLaunch = 0
    private var leftForegroundDuringRun = false
    private var runInProgress = false

    // M3: lifecycle as seen by the app (tests 12–14).
    let m3 = M3Log.shared
    /// Read by background work (test 13b) to count what ran while away.
    nonisolated let inBackground = M3Runner.BackgroundFlag()
    private var backgroundSince: Date?
    private var lockedWhileAway = false
    /// Returns to the foreground since launch; the suspend test waits for one.
    private var returns = 0
    private var lastAway: (seconds: Double, locked: Bool)?
    private var lastLayout: [UUID: String] = [:]
    private var pendingLayout: [UUID: Task<Void, Never>] = [:]
    /// Probe windows open now (each can show its own viewer).
    private(set) var openWindows: [UUID] = []

    static let idleStatus = "Idle · nothing open on any drive · safe to unplug."

    /// True while anything may hold access to a drive.
    /// True while anything may hold access to a drive: a test or check, or a viewer.
    var busy: Bool { activity != nil || !viewerTasks.isEmpty }

    var status: String {
        if closing || !closingViewers.isEmpty { return "Stopping… releasing the drive. Don't unplug yet." }
        if let activityStatus { return activityStatus }
        if !viewerTasks.isEmpty {
            if viewers.count < viewerTasks.count { return "Opening viewer…" }
            let n = viewerTasks.count
            let what = Set(viewerStatus.values).sorted().joined(separator: "; ")
            return ["\(n == 1 ? "Viewer" : "\(n) viewers") open · \(what.isEmpty ? "the drive is in use" : what).", lastOutcome]
                .compactMap { $0 }.joined(separator: " ")
        }
        return [lastOutcome, Self.idleStatus].compactMap { $0 }.joined(separator: " ")
    }

    init() {
        refresh()
        // A viewer session still marked open on disk means the app died
        // while viewing. Record that once on the session itself, so later
        // launches and reports keep saying so.
        if var previous = ViewerStats.loadLast() {
            if previous.open {
                previous.open = false
                previous.endedUnexpectedly = true
                previous.save()
                lastOutcome = previous.inBackground
                    ? "The last viewer session ended while the app was in the background (iOS may close suspended apps). Its numbers are in the report."
                    : "The last viewer session ended unexpectedly in the foreground (likely memory). Its numbers are in the report."
            }
            lastViewer = ViewerSummary(previous)
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.runInProgress == true { self?.leftForegroundDuringRun = true }
            }
        }
        observeLifecycle()
        #if DEBUG
        // Simulator test hook: the system folder picker runs out of process
        // and can't be driven headlessly, so `PROBE_SEED_FOLDER=<name>`
        // registers Documents/<name> as if it had been picked. Exercises
        // bookmark → reopen → run → report; the picker itself is covered
        // on real devices. Never present in Release (TestFlight) builds.
        if let name = ProcessInfo.processInfo.environment["PROBE_SEED_FOLDER"] {
            picked(URL.documentsDirectory.appending(path: name, directoryHint: .isDirectory))
        }
        #endif
    }

    // MARK: - M3 lifecycle and layout

    private func observeLifecycle() {
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (ProbeModel) -> Void) {
            _ = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            }
        }
        on(UIApplication.didEnterBackgroundNotification) { m in
            m.inBackground.set(true)
            m.backgroundSince = .now
            m.lockedWhileAway = false
            m.m3.add("background", m.busy ? "while busy: \(m.status)" : "idle")
        }
        on(UIApplication.didBecomeActiveNotification) { m in
            guard let since = m.backgroundSince else { return }
            let secs = M3Runner.round1(Date().timeIntervalSince(since))
            m.inBackground.set(false)
            m.backgroundSince = nil
            m.lastAway = (secs, m.lockedWhileAway)
            m.returns += 1
            m.m3.add("foreground", "after \(secs) s\(m.lockedWhileAway ? ", was locked" : "")")
        }
        on(UIApplication.protectedDataWillBecomeUnavailableNotification) { m in
            m.lockedWhileAway = true
            m.m3.add("locked", "")
        }
        on(UIApplication.protectedDataDidBecomeAvailableNotification) { m in
            m.m3.add("unlocked", "")
        }
    }

    /// Test 12: the main window's size, size classes, screen and orientation
    /// (`ProbeRootView` reports every change). Repeats are dropped.
    /// Logged once the size has settled for 300 ms, so a Stage Manager or
    /// Split View drag doesn't write an event per frame.
    func layoutChanged(_ description: String, window: UUID) {
        pendingLayout[window]?.cancel()
        pendingLayout[window] = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, description != lastLayout[window] else { return }
            lastLayout[window] = description
            m3.count("layout")
            let tag = openWindows.count > 1 ? "window \(windowNumber(window)) · " : ""
            m3.add("layout", tag + description)
        }
    }

    /// 1-based, in the order windows opened (for the log).
    func windowNumber(_ id: UUID) -> Int { (openWindows.firstIndex(of: id) ?? openWindows.count) + 1 }

    func windowOpened(_ id: UUID) {
        guard !openWindows.contains(id) else { return }
        openWindows.append(id)
        m3.windows(openWindows.count)
        m3.add("window", "opened · \(openWindows.count) open · scenes \(UIApplication.shared.connectedScenes.count)")
    }

    func windowClosed(_ id: UUID) {
        guard openWindows.contains(id) else { return }
        openWindows.removeAll { $0 == id }
        lastLayout[id] = nil
        pendingLayout[id]?.cancel()
        pendingLayout[id] = nil
        m3.add("window", "closed · \(openWindows.count) open\(viewer(in: id) != nil ? " · it had a viewer open" : "")")
    }

    /// "Open another window" asked for one.
    func windowRequested(supported: Bool) {
        m3.add("window", supported ? "another window requested" : "another window requested: not supported here")
    }

    var goldenSummary: String {
        guard let golden else { return "missing (build without golden data)" }
        return "\(golden.metadata.count) images, \(golden.xmp.count) sidecars · exiftool \(golden.exiftoolVersion)"
    }

    private func refresh() {
        folders = store.folders
        reopenChecks = store.checks
        writable = store.writable
    }

    // MARK: - XMP writes

    /// The "Write XMP" switch. Off for every new folder.
    func setWritable(_ folder: SavedFolder, _ on: Bool) {
        guard !busy else {
            lastOutcome = "Can't change Write XMP while the folder is open."
            return
        }
        store.setWritable(folder.id, on)
        refresh()
    }

    /// Writes are allowed only when the switch is on AND the folder opened
    /// on the same drive it was saved from (a different card with the same
    /// folder layout must never be written): the volume seen at open and
    /// the `Drive` every later write is checked against must both be the
    /// saved volume.
    nonisolated static func writesAllowed(switchOn: Bool, saved: VolumeIdentity, now: VolumeIdentity?,
                                          drive: XMPFileWrite.Drive?) -> Bool {
        guard switchOn, let id = saved.identity, let drive, let now else { return false }
        // A share is known by its name, not by the disk behind it: its volume
        // name must match too (`sameVolume`).
        return now.sameVolume(as: saved) && drive.identity == id
    }

    /// Keeps the app running briefly if it goes to the background mid-write,
    /// so a write (or the test's restore) isn't frozen halfway.
    /// Ends once, whichever comes first: `end()` or iOS's expiry.
    final class BackgroundTime: @unchecked Sendable {
        private var id = UIBackgroundTaskIdentifier.invalid
        private let lock = NSLock()

        @MainActor init(_ name: String) {
            let id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                // Time's up: iOS suspends the app next; the write in flight is
                // what the leftover-temp and restore paths are for.
                MainActor.assumeIsolated { self?.end() }
            }
            lock.withLock { self.id = id }
        }

        @MainActor func end() {
            let id = lock.withLock { () -> UIBackgroundTaskIdentifier in
                defer { self.id = .invalid }
                return self.id
            }
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        }
    }

    /// The saved folder an XMP test marker belongs to: same folder on the
    /// same volume (a re-picked folder gets a new id but matches).
    func folder(for marker: XMPTest.Marker) -> SavedFolder? {
        folders.first { $0.folderHash == marker.folderHash && $0.volume.identity == marker.volume }
            ?? folders.first { $0.id == marker.folderID }
    }

    /// True when `folder` is where an unfinished XMP test left test ratings.
    private func hasInterruptedTest(_ folder: SavedFolder) -> Bool {
        guard let marker = xmpInterrupted else { return false }
        return self.folder(for: marker)?.id == folder.id
    }

    /// Forgets an unfinished XMP test without restoring (the owner restored
    /// the card some other way, or doesn't care about it).
    func discardInterruptedTest() {
        guard !busy else { return }
        XMPTest.clearMarker()
        xmpInterrupted = nil
        lastOutcome = "Forgot the unfinished XMP test; its backups stay in the app's storage."
    }

    /// The XMP test on a folder whose Write XMP switch is on.
    func runXMPTest(_ folder: SavedFolder) {
        guard xmpInterrupted == nil else {
            lastOutcome = "The last XMP test didn't finish. Restore its originals first."
            return
        }
        start("Opening folder for the XMP test…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            let found = XMPFileWrite.Drive.of(url)
            guard Self.writesAllowed(switchOn: self.writable.contains(folder.id), saved: folder.volume, now: check.volume,
                                     drive: found), let drive = found else {
                self.lastOutcome = self.writable.contains(folder.id)
                    ? "Not the drive this folder was saved from: nothing written."
                    : "Turn on Write XMP for this folder first."
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            // Going Home stops the test at once, so the restore that always
            // follows fits in the background time iOS gives.
            let bg = BackgroundTime("XMP test")
            let away = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in cancel.set() }
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                NotificationCenter.default.removeObserver(away)
                bg.end()
            }
            let say: @Sendable (String) -> Void = { message in Task { @MainActor in self.progress(message) } }
            let fsType = check.volume?.fsType
            let known = self.knownSampleNames
            let out = await Task.detached(priority: .userInitiated) {
                XMPTest.run(folder: url, folderID: folder.id, folderHash: folder.folderHash, volume: folder.volume.identity,
                            known: known, fsType: fsType, drive: drive, cancel: cancel, progress: say)
            }.value
            self.xmpInterrupted = XMPTest.loadMarker()
            guard !out.expected.isEmpty || !out.result.rows.isEmpty else {
                // Nothing was written: keep the previous test for "Check again".
                self.lastOutcome = "XMP test: \(out.result.outcome)."
                return
            }
            let stored = XMPTest.Stored(result: out.result, folderID: folder.id, expected: out.expected, after: out.after)
            XMPTest.save(stored)
            self.xmpTest = stored
            let report = self.makeReport(run: self.lastRun)
            self.lastReport = report
            ReportStore.save(report)
            self.lastOutcome = "XMP test: \(out.result.outcome). Report saved."
        }
    }

    /// Reads the last XMP test's files again (after a replug or relaunch).
    func recheckXMPTest(_ folder: SavedFolder) {
        guard let stored = xmpTest, stored.folderID == folder.id else {
            lastOutcome = "No XMP test on this folder to check."
            return
        }
        start("Checking the XMP test's files…") { _ in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result))."
                return
            }
            let found = XMPFileWrite.Drive.of(url)
            guard Self.writesAllowed(switchOn: true, saved: folder.volume, now: check.volume, drive: found),
                  let drive = found else {
                url.stopAccessingSecurityScopedResource()
                self.lastOutcome = "Not the drive this folder was saved from: nothing checked."
                return
            }
            let result = await Task.detached { XMPTest.recheck(folder: url, drive: drive, stored: stored) }.value
            url.stopAccessingSecurityScopedResource()
            var updated = stored
            updated.result.recheck = result
            XMPTest.save(updated)
            self.xmpTest = updated
            let report = self.makeReport(run: self.lastRun)
            self.lastReport = report
            ReportStore.save(report)
            self.lastOutcome = "XMP files checked again: \(result.matched)/\(result.total) as expected."
        }
    }

    /// After an interrupted XMP test: puts the backed-up originals back
    /// (same drive only); a sidecar the test created keeps no rating.
    func restoreXMPTest(_ folder: SavedFolder) {
        guard let marker = xmpInterrupted, self.folder(for: marker)?.id == folder.id else { return }
        start("Restoring the XMP test's originals…") { _ in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Plug in the drive the test ran on."
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }
            let found = XMPFileWrite.Drive.of(url)
            guard Self.writesAllowed(switchOn: true, saved: folder.volume, now: check.volume, drive: found),
                  let drive = found else {
                self.lastOutcome = "Not the drive the test ran on: nothing written."
                return
            }
            let bg = BackgroundTime("XMP restore")
            defer { bg.end() }
            let dir = XMPTest.backupRoot.appending(path: marker.backup, directoryHint: .isDirectory)
            var originals: [String: Data] = [:]
            for name in marker.withOriginal {
                guard let data = try? Data(contentsOf: dir.appending(path: name)) else {
                    self.lastOutcome = "A backup is missing; nothing written."
                    return
                }
                originals[name] = data
            }
            let back = await Task.detached {
                XMPTest.restore(folder: url, drive: drive, originals: originals, created: marker.created)
            }.value
            let total = marker.withOriginal.count + marker.created.count
            if back.restored == total {
                XMPTest.clearMarker()
                self.xmpInterrupted = nil
                self.lastOutcome = "Restored: every XMP the test touched has its original back."
            } else {
                self.lastOutcome = "Restored \(back.restored) of \(total): \(back.errors.joined(separator: "; "))"
            }
        }
    }

    /// Saves the viewer's failures for this folder and drive: a photo
    /// written in this session leaves the list, a failed one is (re)added,
    /// and everything else from earlier sessions stays.
    private func updateUnsaved(_ writer: XMPWriteQueue, folderHash: String, volume: String?) {
        let mine = { (u: XMPUnsaved) in u.folderHash == folderHash && u.volume == volume }
        let pending = writer.pending
        let pendingStems = Set(pending.map(\.entry.stem))
        let touched = Set(writer.failures.map(\.stem)).union(pendingStems)
        unsaved.removeAll { mine($0) && (writer.succeeded.contains($0.stem) || touched.contains($0.stem)) }
        // Queued or being written (the newest rating, over an older failure):
        // listed until written, so a kill leaves a record.
        unsaved += pending.map {
            XMPUnsaved(volume: volume, folderHash: folderHash, stem: $0.entry.stem, rating: $0.rating,
                       reason: "waiting to be written when the app stopped (it may have landed: check the photo)", at: .now)
        }
        unsaved += writer.failures.filter { !pendingStems.contains($0.stem) }.map {
            XMPUnsaved(volume: volume, folderHash: folderHash, stem: $0.stem, rating: $0.rating, reason: $0.reason, at: .now)
        }
        XMPUnsaved.save(unsaved)
    }

    /// The sample shoot's file names from the bundled golden data (photos,
    /// then `<stem>.xmp`), for folders that hold a copy of the sample.
    var knownSampleNames: [String] {
        guard let golden else { return [] }
        return golden.metadata.keys.sorted() + golden.xmp.keys.sorted().map { $0 + ".xmp" }
    }

    /// Read-only facts about a folder that lists empty or won't take writes
    /// (`FolderDiagnostics`). `name`: an optional file name to look up directly.
    func diagnose(_ folder: SavedFolder, name: String?) {
        let known = knownSampleNames
        start("Diagnosing the folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                FolderDiagnostics.run(folder: url, folderHash: folder.folderHash, name: name, known: known, cancel: cancel)
            }.value
            url.stopAccessingSecurityScopedResource()
            self.lastDiagnostics = result
            let report = self.makeReport(run: self.lastRun)
            self.lastReport = report
            ReportStore.save(report)
            let best = result.listings.map(\.entries).max() ?? 0
            self.lastOutcome = "Folder diagnosed: the best listing saw \(best) entries. Report saved."
        }
    }

    func clearUnsaved() {
        unsaved = []
        XMPUnsaved.save([])
    }

    /// Folder picked in the system picker (test 1 starts here).
    /// Picking touches no drive, so it works while viewers are open; only a
    /// running test or check (which reads the saved list) blocks it.
    func picked(_ url: URL) {
        guard activity == nil else {
            lastOutcome = "A test or check was running, so the picked folder wasn't saved. Pick it again."
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let saved = try store.add(url)
            lastOutcome = "Saved folder \(saved.folderHash) (\(saved.volume.fsType ?? saved.volume.fileSystem ?? "?"))."
        } catch {
            lastOutcome = "Could not save folder: \(FolderStore.describe(error))."
        }
        refresh()
    }

    func remove(_ folder: SavedFolder) {
        guard activity == nil, !viewerFolders.values.contains(folder.id) else {
            lastOutcome = "Can't remove a folder while a test runs or it's open in a viewer."
            return
        }
        store.remove(folder.id)
        refresh()
    }

    // MARK: - Activities

    /// Starts `work` as the single activity. `work` must check `cancel`
    /// and release every drive access before it returns.
    private func start(_ initialStatus: String, _ work: @escaping @MainActor (CancelFlag) async -> Void) {
        guard !busy, !closing else { return }
        let cancel = CancelFlag()
        activityCancel = cancel
        activityStatus = initialStatus
        lastOutcome = nil
        copied = false
        activity = Task {
            await work(cancel)
            activity = nil
            activityCancel = nil
            activityStatus = nil
        }
    }

    private func progress(_ message: String) {
        if busy, !closing { activityStatus = message }
    }

    /// Test 1: does each saved folder still open (after relaunch, replug, …)?
    /// If a drive isn't there, keep checking for up to 5 minutes and record
    /// how long it took to come back. Close stops all of it.
    func reopenAll() {
        start("Checking saved folders…") { cancel in
            var results: [String] = []
            var missing: [SavedFolder] = []
            for folder in self.store.folders {
                if cancel.isSet { break }
                let (url, check) = await self.store.reopen(folder, list: true)
                url?.stopAccessingSecurityScopedResource()
                results.append(check.result)
                // Only a drive that isn't there is worth waiting for; access
                // or listing problems on a present drive are reported as is.
                if check.result == "resolve-failed" { missing.append(folder) }
            }
            self.refresh()
            self.lastReport = self.makeReport(run: self.lastRun)
            if cancel.isSet {
                self.lastOutcome = "Stopped. Reopen check: " + results.joined(separator: ", ") + "."
                return
            }
            guard !missing.isEmpty else {
                self.lastOutcome = "Reopen check: " + results.joined(separator: ", ") + "."
                return
            }
            await self.waitForDrives(missing, cancel: cancel)
            self.lastReport = self.makeReport(run: self.lastRun)
        }
    }

    /// Checks every 5 s, for at most 5 minutes, whether each drive is back.
    /// Each check only resolves the bookmark (no listing, no file reads).
    private func waitForDrives(_ folders: [SavedFolder], cancel: CancelFlag) async {
        let started = Date()
        var pending = folders
        var attempts = 0
        while !pending.isEmpty, !cancel.isSet, Date().timeIntervalSince(started) < 300 {
            // Sleep in short steps so Close is noticed within a second.
            for _ in 0 ..< 10 where !cancel.isSet { try? await Task.sleep(for: .milliseconds(500)) }
            if cancel.isSet { break }
            attempts += 1
            let secs = Int(Date().timeIntervalSince(started))
            progress("Waiting for the drive to come back… \(secs) s (Close stops this)")
            var stillMissing: [SavedFolder] = []
            for (i, f) in pending.enumerated() {
                if cancel.isSet { stillMissing += pending[i...]; break }
                if await Task.detached(operation: { FolderStore.isReachable(f) }).value {
                    driveEvents.append(DriveEvent(folderHash: f.folderHash, outcome: "back", afterSeconds: secs, attempts: attempts))
                } else {
                    stillMissing.append(f)
                }
            }
            pending = stillMissing
        }
        let secs = Int(Date().timeIntervalSince(started))
        for f in pending {
            driveEvents.append(DriveEvent(folderHash: f.folderHash, outcome: cancel.isSet ? "stopped" : "gave-up",
                                          afterSeconds: secs, attempts: attempts))
        }
        if cancel.isSet {
            lastOutcome = "Stopped waiting for the drive."
        } else {
            lastOutcome = pending.isEmpty
                ? "Drive back. Tap “Reopen saved folders” to check the saved folder."
                : "Drive didn't come back within 5 minutes."
        }
    }

    /// M2: open the viewer on a folder in `window`. Each window can have its
    /// own viewer (two folders side by side on a Duo or iPad); a folder
    /// can be open in one window at a time, and no test runs meanwhile.
    /// The folder stays open until Done or Close; then every read and write
    /// is awaited before access is released.
    func openViewer(_ folder: SavedFolder, window: UUID = ProbeModel.mainWindow) {
        guard canOpenViewer(in: window) else { return }
        guard !viewerFolders.values.contains(folder.id) else {
            lastOutcome = "That folder is already open in another window."
            return
        }
        let cancel = CancelFlag()
        let id = UUID()
        windowOf[id] = window
        viewerFolders[id] = folder.id
        // A previous viewer's outcome (it may say ratings weren't saved)
        // stays visible in the status line.
        copied = false
        let task = Task {
            await self.runViewer(folder, id: id, cancel: cancel)
            self.viewerTasks[id] = nil
            self.viewerFolders[id] = nil
            self.windowOf[id] = nil
            self.closingViewers.remove(id)
            if self.viewerTasks.isEmpty { self.viewerNotes = [] }
            UIApplication.shared.isIdleTimerDisabled = !self.viewers.isEmpty
        }
        viewerTasks[id] = (task, cancel)
    }

    /// The window (1-based) whose viewer has `folder` open, if any.
    func windowShowing(_ folder: SavedFolder) -> Int? {
        guard let id = viewerFolders.first(where: { $0.value == folder.id })?.key, let window = windowOf[id] else { return nil }
        return windowNumber(window)
    }

    /// The viewer shown in `window`, if any.
    func viewerID(in window: UUID) -> UUID? { windowOf.first { $0.value == window }?.key }
    func viewer(in window: UUID) -> ViewerSession? { viewerID(in: window).flatMap { viewers[$0] } }
    func isClosingViewer(in window: UUID) -> Bool { viewerID(in: window).map(closingViewers.contains) ?? false }

    /// No test activity, not closing, no viewer in this window, and no
    /// viewer test running elsewhere (opening one resizes the shared cache).
    func canOpenViewer(in window: UUID) -> Bool {
        activity == nil && !closing && viewerID(in: window) == nil
            && !viewers.values.contains { $0.testRunning != nil }
    }

    /// Viewers whose window isn't this one, for the main screen: a window
    /// that went away leaves its viewer reachable from another.
    func otherViewers(than window: UUID) -> [(id: UUID, title: String, symbol: String)] {
        viewers.filter { windowOf[$0.key] != window }.map { ($0.key, $0.value.title, $0.value.symbol) }
            .sorted { $0.title < $1.title }
    }

    /// A test or check is running (viewers don't count).
    var activityRunning: Bool { activity != nil }

    /// Shows viewer `id` in `window` (which must have none).
    func moveViewer(_ id: UUID, to window: UUID) {
        guard viewerID(in: window) == nil, viewers[id] != nil else { return }
        windowOf[id] = window
        m3.add("window", "viewer moved to window \(windowNumber(window))")
    }

    private func runViewer(_ folder: SavedFolder, id: UUID, cancel: CancelFlag) async {
        let (url, check) = await self.store.reopen(folder, list: false)
        self.refresh()
        guard let url else {
            self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
            return
        }
        if cancel.isSet {
            url.stopAccessingSecurityScopedResource()
            self.lastOutcome = "Stopped before the viewer opened."
            return
        }
        let switchOn = self.writable.contains(folder.id)
        let drive = XMPFileWrite.Drive.of(url)
        let interrupted = self.hasInterruptedTest(folder)
        let canWrite = Self.writesAllowed(switchOn: switchOn, saved: folder.volume, now: check.volume, drive: drive)
            && !interrupted
        let writer = canWrite ? drive.map { XMPWriteQueue(drive: $0) } : nil
        var note: String?
        if switchOn, !canWrite {
            note = interrupted ? "XMP off: restore the unfinished XMP test first. Ratings stay in memory."
                : folder.volume.identity == nil && folder.volume.isLocal == false
                ? "XMP off: this share was saved by an older build. Pick the folder again. Ratings stay in memory."
                : drive == nil ? "XMP off: this drive has no volume ID, or the folder couldn't be checked. Ratings stay in memory."
                : folder.volume.identity != nil && check.volume?.identity == folder.volume.identity
                    && drive!.identity != folder.volume.identity
                ? "XMP off: the drive changed while opening. Ratings stay in memory."
                : "XMP off: not the drive this folder was saved from. Ratings stay in memory."
        }
        let volume = folder.volume.identity
        writer?.onChange = { [weak writer] in
            guard let writer else { return }
            self.updateUnsaved(writer, folderHash: folder.folderHash, volume: volume)
        }
        let session = ViewerSession(folder: url, folderHash: folder.folderHash, cancel: cancel,
                                    xmpWriter: writer, xmpNote: note,
                                    title: folder.title, symbol: folder.volume.kind.symbol)
        self.viewers[id] = session
        self.viewerStatus[id] = canWrite ? "ratings are written to XMP files" : "the drive is in use"
        UIApplication.shared.isIdleTimerDisabled = true
        await session.load()
        while !cancel.isSet { try? await Task.sleep(for: .milliseconds(200)) }
        await session.shutdown()
        // Every queued rating is on the card before access is released;
        // failed ones are tried once more, and what still fails is kept.
        var failedNote = ""
        if let writer {
            let bg = BackgroundTime("XMP writes")
            await writer.finish()
            bg.end()
            self.lastViewerXMP = writer.summary
            self.updateUnsaved(writer, folderHash: folder.folderHash, volume: volume)
            if !writer.failures.isEmpty { failedNote += " \(writer.failures.count) RATINGS NOT SAVED to XMP: see the list." }
            if writer.folderSyncFailures > 0 {
                failedNote += " Folder flush failed \(writer.folderSyncFailures)×: the last ratings may not survive pulling the card yet."
            }
        }
        url.stopAccessingSecurityScopedResource()
        self.viewerStatus[id] = nil
        self.lastViewer = ViewerSummary(session.stats)
        self.lastBenchmark = nil
        self.viewers[id] = nil
        let report = self.makeReport(run: self.lastRun)
        self.lastReport = report
        ReportStore.save(report)
        // Notes from every viewer closed while others stay open stay visible.
        let closeNote = failedNote.trimmingCharacters(in: .whitespaces)
        if !closeNote.isEmpty, !self.viewerNotes.contains(closeNote) { self.viewerNotes.append(closeNote) }
        self.lastOutcome = (["Viewer closed. Report saved."] + self.viewerNotes).joined(separator: " ")
    }

    /// Done in a viewer: stop that viewer and release its folder (other
    /// windows' viewers keep going).
    func closeViewer(in window: UUID = ProbeModel.mainWindow) {
        if let id = viewerID(in: window) { closeViewer(id: id) }
    }

    func closeViewer(id: UUID) {
        guard let v = viewerTasks[id], !closingViewers.contains(id) else { return }
        closingViewers.insert(id)
        v.cancel.set()
    }

    /// Tests 3–7 on one folder.
    func run(_ folder: SavedFolder) {
        start("Opening folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                self.lastReport = self.makeReport(run: nil)
                return
            }
            if cancel.isSet {
                url.stopAccessingSecurityScopedResource()
                self.lastOutcome = "Stopped before the test started."
                return
            }
            // A run takes minutes; don't let auto-lock suspend it mid-way.
            UIApplication.shared.isIdleTimerDisabled = true
            let result = await self.runTests(url, folder, cancel)
            url.stopAccessingSecurityScopedResource()
            UIApplication.shared.isIdleTimerDisabled = false
            self.lastRun = result
            self.lastBenchmark = nil
            let report = self.makeReport(run: result)
            self.lastReport = report
            ReportStore.save(report)
            if result.cancelled {
                self.lastOutcome = "Stopped after \(result.seconds) s. Partial report saved."
            } else {
                self.lastOutcome = "Done in \(result.seconds) s. Report saved."
                    + (result.interrupted ? " The app left the foreground: timings are unreliable, run again." : "")
            }
        }
    }

    /// Tests 3–7 on an open folder.
    private func runTests(_ url: URL, _ folder: SavedFolder, _ cancel: CancelFlag) async -> RunResult {
        runsThisLaunch += 1
        leftForegroundDuringRun = false
        runInProgress = true
        let runner = BenchmarkRunner(folder: url, folderHash: folder.folderHash, golden: golden,
                                     runNumber: runsThisLaunch, cancel: cancel) { message in
            // The model lives as long as the app; a strong capture is fine.
            Task { @MainActor in self.progress(message) }
        }
        var result = await Task.detached(priority: .userInitiated) { runner.run() }.value
        runInProgress = false
        result.interrupted = leftForegroundDuringRun
        return result
    }

    /// One click on the sample shoot: sample check, tests 3–7, the viewer's
    /// decode + upload on fixed files, the upload comparison; then the report
    /// is saved and copied. See `QuickBenchmark`.
    func benchmark(_ folder: SavedFolder) {
        start("Benchmark: opening folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            UIApplication.shared.isIdleTimerDisabled = true
            let started = Date()
            var bench = QuickBenchmark(thermalStart: ProbeReport.thermalName(ProcessInfo.processInfo.thermalState))
            let say: @Sendable (String) -> Void = { message in Task { @MainActor in self.progress(message) } }
            self.progress("Benchmark: checking the sample…")
            let golden = self.golden
            let listed = await Task.detached { try? QuickBenchmark.sampleCheck(folder: url, golden: golden) }.value
            bench.sample = listed?.0
            let urls = listed?.1 ?? []
            if !cancel.isSet {
                self.lastRun = await self.runTests(url, folder, cancel)
            }
            // Keep watching for the app leaving the foreground (runTests
            // reset the flag when it started).
            self.runInProgress = true
            if !cancel.isSet {
                bench.pipeline = await Task.detached(priority: .userInitiated) {
                    await QuickBenchmark.pipeline(urls, cancel: cancel, progress: say)
                }.value
            }
            if !cancel.isSet {
                bench.rawComparison = await Task.detached(priority: .userInitiated) {
                    await QuickBenchmark.rawComparison(urls, cancel: cancel, progress: say)
                }.value
            }
            if !cancel.isSet {
                bench.uploadComparisons = await Task.detached(priority: .userInitiated) {
                    QuickBenchmark.comparisons(urls, cancel: cancel, progress: say)
                }.value
            }
            url.stopAccessingSecurityScopedResource()
            UIApplication.shared.isIdleTimerDisabled = false
            self.runInProgress = false
            bench.interrupted = self.leftForegroundDuringRun
            bench.cancelled = cancel.isSet
            bench.seconds = Int(Date().timeIntervalSince(started))
            bench.thermalEnd = ProbeReport.thermalName(ProcessInfo.processInfo.thermalState)
            self.lastBenchmark = bench
            // This run's numbers only: an older viewer session would mix in.
            self.lastViewer = nil
            let report = self.makeReport(run: self.lastRun)
            self.lastReport = report
            ReportStore.save(report)
            if bench.cancelled {
                self.lastOutcome = "Benchmark stopped after \(bench.seconds) s. Partial report saved."
            } else {
                self.copyReport()
                self.lastOutcome = "Benchmark done in \(bench.seconds) s. Report saved and copied."
                    + (bench.interrupted ? " The app left the foreground: timings are unreliable, run again." : "")
            }
        }
    }

    // MARK: - M3 tests

    /// Test 13a: hold the folder and an open file across a trip to the
    /// background, then check what still works on return. Waits up to 10
    /// minutes in the foreground for the person to leave (no limit while
    /// away). The crash marker covers iOS ending the app while it's away.
    func suspendTest(_ folder: SavedFolder) {
        start("Suspend test: opening folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            let files = await Task.detached { M3Runner.images(in: url) }.value
            guard let first = files.first, let handle = try? M3Runner.openUncached(first) else {
                url.stopAccessingSecurityScopedResource()
                self.lastOutcome = "Suspend test: no photo in the folder to hold open."
                return
            }
            var result = SuspendResult(at: .now, sameHandle: "not run", listing: "not run", freshRead: "not run",
                                       bookmarkAttempts: [], outcome: "running")
            self.m3.set(suspend: result)
            self.m3.setMarker("suspend test (held open while away)")
            let before = await Task.detached { M3Runner.readHead(handle) }.value
            self.m3.add("test", "suspend test: waiting (read before leaving: \(before))")
            self.progress("Suspend test: go to the Home Screen or lock the phone for at least 30 s, then come back. Close stops this.")
            let returnsAtStart = self.returns
            var waitedInForeground: TimeInterval = 0
            var longestPause: TimeInterval = 0
            var tick = Date()
            while !cancel.isSet, self.returns == returnsAtStart, waitedInForeground < 600 {
                try? await Task.sleep(for: .milliseconds(250))
                let gap = Date().timeIntervalSince(tick)
                tick = .now
                longestPause = max(longestPause, gap)
                if self.backgroundSince == nil { waitedInForeground += gap }
            }
            // didBecomeActive may land just after a long sleep ends.
            if self.returns == returnsAtStart, !cancel.isSet { await Task.yield() }
            result.longestPauseSeconds = M3Runner.round1(longestPause)
            if self.returns != returnsAtStart {
                result.outcome = "came back"
                result.secondsInBackground = self.lastAway?.seconds
                result.locked = self.lastAway?.locked ?? false
                self.progress("Suspend test: checking the folder…")
                // The bookmark first, before anything else warms up the drive:
                // the reopen after a return is where FileProvider -2001 was seen.
                for delay in [0, 0.25, 0.5, 1, 2] {
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    let r = await Task.detached { M3Runner.resolveOnce(folder) }.value
                    result.bookmarkAttempts.append(r)
                    if r.hasPrefix("ok") { break }
                }
                let other = files.count > 1 ? files[1] : nil
                let checks = await Task.detached { () -> (String, String, String) in
                    // A range the read before leaving didn't touch: 1 MB in,
                    // or the second half of a smaller file.
                    let size = (try? handle.seekToEnd()) ?? 0
                    let same = size > 256 * 1024
                        ? M3Runner.readHead(handle, at: min(1 << 20, size / 2))
                        : "file too small (\(size) bytes)"
                    let listing: String
                    do {
                        _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
                        listing = "ok"
                    } catch {
                        listing = FolderStore.describe(error)
                    }
                    var fresh = "only one photo"
                    if let other {
                        do {
                            let h = try M3Runner.openUncached(other)
                            fresh = M3Runner.readHead(h)
                            try? h.close()
                        } catch {
                            fresh = FolderStore.describe(error)
                        }
                    }
                    return (same, listing, fresh)
                }.value
                (result.sameHandle, result.listing, result.freshRead) = checks
            } else {
                result.outcome = cancel.isSet ? "stopped" : "timed out"
            }
            try? handle.close()
            url.stopAccessingSecurityScopedResource()
            self.m3.clearMarker()
            self.m3.set(suspend: result)
            self.m3.add("test", "suspend test: \(result.outcome)")
            self.finishM3("Suspend test: \(result.outcome).")
        }
    }

    /// Test 13b: a `BGContinuedProcessingTask` that reads the folder for two
    /// minutes and keeps going after the person leaves the app.
    func continuedTest(_ folder: SavedFolder) {
        start("Background read test: opening folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            let files = await Task.detached { M3Runner.images(in: url) }.value
            var result = ContinuedResult(at: .now, registered: M3Runner.registerOnce(),
                                         gpuSupported: BGTaskScheduler.supportedResources.contains(.gpu),
                                         outcome: "running")
            result.folderFiles = files.count
            self.m3.set(continued: result)
            var box: M3Runner.TaskBox?
            if files.isEmpty {
                result.outcome = "no files"
            } else if result.registered {
                let request = BGContinuedProcessingTaskRequest(identifier: M3Runner.continuedIdentifier,
                                                               title: "PhotoX Probe", subtitle: "Reading the folder")
                request.strategy = .fail
                let asked = Date()
                let outcome: M3Runner.Handoff.Outcome = await withCheckedContinuation { c in
                    let ticket = M3Runner.handoff.wait(c)
                    // Apple: don't submit from the main thread.
                    Task.detached {
                        BGTaskScheduler.shared.submitTaskRequest(request) { error in
                            if let error { M3Runner.handoff.giveUp(ticket, .refused(M3Runner.describeSchedulerError(error))) }
                        }
                    }
                    Task {
                        // Up to 10 s for the task to start; Close ends the wait.
                        for _ in 0 ..< 40 where !cancel.isSet { try? await Task.sleep(for: .milliseconds(250)) }
                        M3Runner.handoff.giveUp(ticket, .noTask)
                    }
                }
                switch outcome {
                case .started(let b):
                    box = b
                    result.started = true
                    result.startDelayMs = M3Runner.round1(Date().timeIntervalSince(asked) * 1000)
                    self.m3.setMarker("background read test")
                    self.m3.add("test", "background read test: started")
                    self.progress("Background read test (2 min): go to the Home Screen now and come back in a minute or two. Close stops it.")
                    let started = result
                    let background = self.inBackground
                    result = await Task.detached(priority: .userInitiated) {
                        M3Runner.continued(b, files: files, cancel: cancel, background: background, into: started)
                    }.value
                case .refused(let e):
                    result.submitError = e
                    result.outcome = "refused"
                case .noTask:
                    result.outcome = cancel.isSet ? "stopped" : "never started"
                }
            } else {
                result.outcome = "register failed"
            }
            // Save and release the folder before ending the system task: once
            // it ends, iOS may suspend the app straight away.
            url.stopAccessingSecurityScopedResource()
            self.m3.clearMarker()
            self.m3.set(continued: result)
            self.m3.add("test", "background read test: \(result.outcome)")
            box?.task.setTaskCompleted(success: !(box?.expired.isSet ?? true))
            self.finishM3("Background read test: \(result.outcome)\(result.submitError.map { " (\($0))" } ?? "").")
        }
    }

    /// Test 14: read the folder over and over until the card is pulled.
    /// Spare card or SSD only. A read stuck on the pulled card shows up in
    /// the status; a crash shows up on the next launch (crash marker).
    func pullTest(_ folder: SavedFolder) {
        start("Pull test: opening folder…") { cancel in
            let (url, check) = await self.store.reopen(folder, list: false)
            self.refresh()
            guard let url else {
                self.lastOutcome = "Folder didn't open (\(check.result)). Pick it again."
                return
            }
            let files = await Task.detached { M3Runner.images(in: url) }.value
            guard !files.isEmpty else {
                url.stopAccessingSecurityScopedResource()
                self.m3.set(pull: PullResult(at: .now, seconds: 0, files: 0, megabytes: 0, longestStepSeconds: 0,
                                             outcome: "no files"))
                self.finishM3("Pull test: no photos in the folder.")
                return
            }
            self.m3.set(pull: PullResult(at: .now, seconds: 0, files: 0, megabytes: 0, longestStepSeconds: 0,
                                         outcome: "running"))
            UIApplication.shared.isIdleTimerDisabled = true
            self.m3.add("test", "pull test: started")
            let reading = "Pull test: reading. Pull the card or SSD out now (spare card or SSD only). Close stops this."
            self.progress(reading)
            let live = M3Runner.Live()
            let watchdog = Task { @MainActor in
                var stuckShown = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    // A RAW decode normally takes ~1 s; a read of one file well under.
                    if let c = live.current, c.seconds >= (c.name == "read" ? 3 : 8) {
                        self.progress("Pull test: a \(c.name) has been stuck for \(Int(c.seconds)) s. Don't unplug anything else.")
                        stuckShown = true
                    } else if stuckShown {
                        self.progress(reading)
                        stuckShown = false
                    }
                }
            }
            let log = self.m3
            let result = await Task.detached(priority: .userInitiated) {
                await M3Runner.pull(files, cancel: cancel, live: live, log: log)
            }.value
            watchdog.cancel()
            url.stopAccessingSecurityScopedResource()
            UIApplication.shared.isIdleTimerDisabled = false
            self.m3.set(pull: result)
            self.m3.add("test", "pull test: \(result.outcome)\(result.error.map { " (\($0))" } ?? "")")
            guard result.outcome == "error", !cancel.isSet else {
                self.finishM3("Pull test: \(result.outcome).")
                return
            }
            // Same 5-minute wait as the reopen check: plug it back in.
            self.progress("Pull test: error caught. Plug the card or SSD back in to time its return. Close skips this.")
            await self.waitForDrives([folder], cancel: cancel)
            self.finishM3("Pull test: error caught after \(result.errorAfterSeconds ?? 0) s. \(self.lastOutcome ?? "")")
        }
    }

    private func finishM3(_ outcome: String) {
        let report = makeReport(run: lastRun)
        lastReport = report
        ReportStore.save(report)
        lastOutcome = outcome + " Report saved."
    }

    /// Close: stop the current activity and wait until it has released every
    /// drive access. The app stays open. If a read is stuck on a half-removed
    /// drive, the status keeps saying "don't unplug yet" rather than claiming
    /// it's safe.
    /// Close: stops the running test or check and every open viewer, and
    /// waits until every drive access is released.
    func closeFolder() {
        guard !closing, busy else { return }
        closing = true
        activityCancel?.set()
        for (id, v) in viewerTasks {
            closingViewers.insert(id)
            v.cancel.set()
        }
        let tasks = [activity].compactMap { $0 } + viewerTasks.values.map(\.task)
        Task {
            for t in tasks { await t.value }
            closing = false
        }
    }

    private func makeReport(run: RunResult?) -> ProbeReport {
        // Keep the report small: the last 10 checks, volume details only
        // when they changed (the first one is in the run result / folder).
        let checks = reopenChecks.suffix(10).map { c -> ReopenCheck in
            var c = c
            if c.volumeChanged != true { c.volume = nil }
            return c
        }
        return ProbeReport(device: ProbeReport.device(),
                           golden: golden.map { "\($0.metadata.count) images · exiftool \($0.exiftoolVersion)" },
                           run: run, reopenChecks: checks, driveEvents: Array(driveEvents.suffix(10)),
                           viewer: lastViewer, benchmark: lastBenchmark, m3: M3Summary(m3.state),
                           xmpTest: xmpTest?.result, xmpViewer: lastViewerXMP, folderDiagnostics: lastDiagnostics)
    }

    /// Report from saved state only (e.g. after an unexpected viewer end).
    func buildReport() {
        lastReport = makeReport(run: lastRun)
    }

    func copyReport() {
        guard let lastReport else { return }
        UIPasteboard.general.string = lastReport.pasteText
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            copied = false
        }
    }
}
