import Foundation

/// The M3 part of the shareable report: checklist marks, key and layout
/// counts, the three tests' results and the last events. Nil (left out)
/// when nothing M3 has happened yet.
struct M3Summary: Codable, Sendable {
    var launches: Int
    var marks: [String: String]
    var arrows: Int
    var toggles: Int
    var keyRepeats: Int
    var keyRepeatMs: Stats
    var layoutChanges: Int
    var viewerLayouts: Int
    /// The viewer's canvas created again while the viewer stayed open: the
    /// photo has to be uploaded again (state kept by the session, not the view).
    var canvasRebuilds: Int
    /// Most probe windows open at once (1 = never more than one).
    var maxWindows: Int?
    var crashMarkers: [String]
    var suspend: SuspendResult?
    var continued: ContinuedResult?
    var pull: PullResult?
    var events: [M3Log.Event]

    init?(_ s: M3Log.State) {
        guard !s.marks.isEmpty || s.keys.arrows + s.keys.toggles > 0 || s.viewerResizes > 0 || !s.crashMarkers.isEmpty
                || s.maxWindows > 1
                || s.suspend != nil || s.continued != nil || s.pull != nil else { return nil }
        launches = s.launches
        marks = s.marks.mapValues(\.rawValue)
        arrows = s.keys.arrows
        toggles = s.keys.toggles
        keyRepeats = s.keys.repeats
        keyRepeatMs = Stats(s.keys.repeatMs)
        layoutChanges = s.layoutChanges
        viewerLayouts = s.viewerResizes
        canvasRebuilds = s.canvasRebuilds
        maxWindows = s.maxWindows
        crashMarkers = s.crashMarkers
        suspend = s.suspend
        continued = s.continued
        pull = s.pull
        events = Array(s.events.suffix(40))
    }

    var lines: [String] {
        var out: [String] = []
        let checks = M3Log.checklist.map { "\($0.id) \(marks[$0.id] ?? "–")" }.joined(separator: " · ")
        out.append("M3 checklist: \(checks)")
        out.append("M3 layout: \(layoutChanges) window changes · \(viewerLayouts) viewer resizes · canvas rebuilt \(canvasRebuilds)× · windows at once max \(maxWindows ?? 0) · keys: arrows \(arrows), X \(toggles), repeats \(keyRepeats)\(keyRepeatMs.n > 0 ? " (p50 \(keyRepeatMs.p50) ms apart)" : "")")
        if let r = suspend {
            let pause = r.longestPauseSeconds.map { " · app paused \($0) s" } ?? ""
            out.append("M3 suspend: \(r.outcome)\(r.secondsInBackground.map { " after \($0) s away" } ?? "")\(r.locked ? " (lock seen)" : "")\(pause) · bookmark \(r.bookmarkAttempts.isEmpty ? "not tried" : r.bookmarkAttempts.joined(separator: " → ")) · same handle \(r.sameHandle) · listing \(r.listing) · fresh read \(r.freshRead)")
        }
        if let r = continued {
            let run = r.started
                ? "started after \(r.startDelayMs ?? 0) ms · \(r.seconds) s, \(r.files) files (\(r.rounds) passes over \(r.folderFiles)), \(r.filesInBackground) in background (\(r.secondsInBackground) s)\(r.errors > 0 ? " · \(r.errors) errors" : "")"
                : (r.submitError.map { "submit: \($0)" } ?? "no task started")
            out.append("M3 background read: \(r.outcome)\(r.started || r.submitError != nil ? " · \(run)" : "") · GPU in background \(r.gpuSupported ? "supported" : "no")")
        }
        if let r = pull {
            let err = r.error.map { " · \(r.errorStep ?? "?") failed after \(r.errorAfterSeconds ?? 0) s: \($0)" } ?? ""
            out.append("M3 pull: \(r.outcome) · \(r.files) files, \(r.megabytes) MB in \(r.seconds) s\(err) · longest step \(r.longestStepSeconds) s")
        }
        for c in crashMarkers { out.append("M3 APP ENDED (crash, kill or iOS eviction) during: \(c)") }
        return out
    }
}
