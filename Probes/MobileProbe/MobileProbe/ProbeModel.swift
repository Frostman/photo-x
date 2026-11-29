import Foundation
import Observation
import UIKit

/// One per app (held by `PhotoXProbeApp`), so a second iPad window shares
/// the same store and can't start a parallel run.
@MainActor
@Observable
final class ProbeModel {
    private let store = FolderStore()
    let golden = Golden.loadBundled()

    private(set) var folders: [SavedFolder] = []
    private(set) var reopenChecks: [ReopenCheck] = []
    private(set) var running = false
    private(set) var status = "Pick a folder with a copy of the sample shoot."
    private(set) var lastReport: ProbeReport?
    private(set) var copied = false
    /// Runs since launch. Run 2+ on the same mounted card can be served
    /// partly from iOS's file cache; the report shows the run number.
    private var runsThisLaunch = 0
    /// Set when the app leaves the foreground during a run.
    private var leftForegroundDuringRun = false

    init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.running == true { self?.leftForegroundDuringRun = true }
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
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let saved = try store.add(url)
            status = "Saved folder \(saved.folderHash) (\(saved.volume.fsType ?? saved.volume.fileSystem ?? "?"))."
        } catch {
            status = "Could not save folder: \(FolderStore.describe(error))"
        }
        refresh()
    }

    func remove(_ folder: SavedFolder) {
        store.remove(folder.id)
        refresh()
    }

    /// Test 1: does each saved folder still open (after relaunch, replug, …)?
    func reopenAll() {
        guard !running else { return }
        running = true
        status = "Checking saved folders…"
        Task {
            var results: [String] = []
            for folder in store.folders {
                let (url, check) = await store.reopen(folder, list: true)
                url?.stopAccessingSecurityScopedResource()
                results.append(check.result)
            }
            refresh()
            running = false
            status = "Reopen check: " + results.joined(separator: ", ")
            lastReport = makeReport(run: nil)
            copied = false
        }
    }

    /// Tests 3–7 on one folder.
    func run(_ folder: SavedFolder) {
        guard !running else { return }
        running = true
        copied = false
        status = "Opening folder…"
        Task {
            let (url, check) = await store.reopen(folder, list: false)
            refresh()
            guard let url else {
                running = false
                status = "Folder didn't open (\(check.result)). Pick it again."
                lastReport = makeReport(run: nil)
                return
            }
            runsThisLaunch += 1
            leftForegroundDuringRun = false
            // A run takes minutes; don't let auto-lock suspend it mid-way.
            UIApplication.shared.isIdleTimerDisabled = true
            let runner = BenchmarkRunner(folder: url, folderHash: folder.folderHash, golden: golden,
                                         runNumber: runsThisLaunch) { message in
                // The model lives as long as the app; a strong capture is fine.
                Task { @MainActor in
                    if self.running { self.status = message }
                }
            }
            var result = await Task.detached(priority: .userInitiated) {
                let r = runner.run()
                url.stopAccessingSecurityScopedResource()
                return r
            }.value
            UIApplication.shared.isIdleTimerDisabled = false
            result.interrupted = leftForegroundDuringRun
            running = false
            let report = makeReport(run: result)
            lastReport = report
            ReportStore.save(report)
            status = "Done in \(result.seconds) s. Report saved."
                + (result.interrupted ? " The app left the foreground: timings are unreliable, run again." : "")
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
                           run: run, reopenChecks: checks)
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
