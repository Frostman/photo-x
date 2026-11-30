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
    private(set) var lastReport: ProbeReport?
    private(set) var copied = false
    private(set) var driveEvents: [DriveEvent] = []
    /// The open viewer (M2); nil when closed. Its folder access is the
    /// current activity, so Close and "safe to unplug" cover it too.
    private(set) var viewer: ViewerSession?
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

    static let idleStatus = "Idle · nothing open on any drive · safe to unplug."

    /// True while anything may hold access to a drive.
    var busy: Bool { activity != nil }

    var status: String {
        if closing { return "Stopping… releasing the drive. Don't unplug yet." }
        if let activityStatus { return activityStatus }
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

    var goldenSummary: String {
        guard let golden else { return "missing (build without golden data)" }
        return "\(golden.metadata.count) images, \(golden.xmp.count) sidecars · exiftool \(golden.exiftoolVersion)"
    }

    private func refresh() {
        folders = store.folders
        reopenChecks = store.checks
    }

    /// Folder picked in the system picker (test 1 starts here).
    func picked(_ url: URL) {
        guard !busy else {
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
        guard !busy else {
            lastOutcome = "Can't remove a folder while a test or check is running."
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

    /// M2: open the viewer on a folder. The folder stays open (one activity)
    /// until Done or Close; then every read is awaited before release.
    func openViewer(_ folder: SavedFolder) {
        start("Opening viewer…") { cancel in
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
            let session = ViewerSession(folder: url, folderHash: folder.folderHash, cancel: cancel)
            self.viewer = session
            self.progress("Viewer open · the drive is in use.")
            UIApplication.shared.isIdleTimerDisabled = true
            await session.load()
            while !cancel.isSet { try? await Task.sleep(for: .milliseconds(200)) }
            await session.shutdown()
            UIApplication.shared.isIdleTimerDisabled = false
            url.stopAccessingSecurityScopedResource()
            self.lastViewer = ViewerSummary(session.stats)
            self.lastBenchmark = nil
            self.viewer = nil
            let report = self.makeReport(run: self.lastRun)
            self.lastReport = report
            ReportStore.save(report)
            self.lastOutcome = "Viewer closed. Report saved."
        }
    }

    /// Done in the viewer = Close: stop everything and release the drive.
    func closeViewer() { closeFolder() }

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

    /// Close: stop the current activity and wait until it has released every
    /// drive access. The app stays open. If a read is stuck on a half-removed
    /// drive, the status keeps saying "don't unplug yet" rather than claiming
    /// it's safe.
    func closeFolder() {
        guard !closing, let task = activity else { return }
        closing = true
        activityCancel?.set()
        Task {
            await task.value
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
                           viewer: lastViewer, benchmark: lastBenchmark)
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
