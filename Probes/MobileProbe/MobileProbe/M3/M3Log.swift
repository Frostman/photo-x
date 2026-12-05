import Foundation
import Observation

/// M3 (tests 12–14): what happened to the UI and the app's lifecycle, kept
/// on disk so a run that ends in a crash, a hang or an iOS kill still shows
/// up in the next launch's report. Counts, sizes, timings and error codes
/// only: no file or folder names.
///
/// Lives in Application Support/PhotoXProbe/ (the app's own container),
/// like the saved folders and the viewer session.
@MainActor
@Observable
final class M3Log {
    static let shared = M3Log()

    struct Event: Codable, Sendable {
        var at: Date
        /// "launch", "background", "foreground", "locked", "unlocked",
        /// "layout", "viewer-layout", "crash-marker", "test".
        var kind: String
        var detail: String
    }

    enum Mark: String, Codable, CaseIterable, Sendable {
        case notTried = "–", pass = "pass", fail = "fail"
    }

    /// The manual checklist: (id, what to do and what to look for).
    nonisolated static let checklist: [(id: String, text: String)] = [
        ("12-rotate", "Rotate with a photo open: same photo, sharp, controls fit"),
        ("12-fold", "Duo: fold and unfold with a photo open: same photo, nothing lost"),
        ("12-ipad", "iPad: Split View / Stage Manager resize keeps the photo"),
        ("12-windows", "Duo/iPad: “Open another window”, a viewer on a different folder in each, side by side"),
        ("12-keys", "Keyboard: ← → move, X switches RAW, holding → keeps moving"),
        ("13-home", "Viewer open → Home Screen 30 s → back: photo there, swipe works"),
        ("13-lock", "Viewer open → lock 1 min → unlock: photo there, swipe works"),
        ("14-pull", "Pull test: clear message, no crash, no hang"),
    ]

    struct Keys: Codable, Sendable {
        var arrows = 0
        var toggles = 0
        /// Same key again within 250 ms: a held key repeating.
        var repeats = 0
        /// Intervals between repeats, last 200.
        var repeatMs: [Double] = []
    }

    struct State: Codable, Sendable {
        var events: [Event] = []
        var marks: [String: Mark] = [:]
        var keys = Keys()
        var suspend: SuspendResult?
        var continued: ContinuedResult?
        var pull: PullResult?
        var launches = 0
        // Kept apart from the event ring so a burst of events (a Stage
        // Manager drag) can't push them out.
        var crashMarkers: [String] = []
        var layoutChanges = 0
        var viewerResizes = 0
        /// The viewer's canvas created again while the viewer stayed open.
        var canvasRebuilds = 0
        /// Most probe windows open at the same time.
        var maxWindows = 0

        init() {}

        /// Tolerant: a field added by a later build, or a result whose shape
        /// changed, is left at its default instead of losing the whole file
        /// (checklist marks included).
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
                ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
            }
            events = get(.events, [])
            marks = get(.marks, [:])
            keys = get(.keys, Keys())
            suspend = get(.suspend, nil)
            continued = get(.continued, nil)
            pull = get(.pull, nil)
            launches = get(.launches, 0)
            crashMarkers = get(.crashMarkers, [])
            layoutChanges = get(.layoutChanges, 0)
            viewerResizes = get(.viewerResizes, 0)
            canvasRebuilds = get(.canvasRebuilds, 0)
            maxWindows = get(.maxWindows, 0)
        }
    }

    private(set) var state = State()
    private let directory: URL
    private var url: URL { directory.appending(path: "m3.json") }
    /// Written before a risky step and removed after it, from any thread:
    /// still there at launch = the app died during that step.
    nonisolated let markerURL: URL
    private var lastKey: (input: String, at: Date)?

    static let maxEvents = 300

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "PhotoXProbe", directoryHint: .isDirectory)) {
        self.directory = directory
        markerURL = directory.appending(path: "m3-in-flight.txt")
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: directory.appending(path: "m3.json")),
           let s = try? dec.decode(State.self, from: data) {
            state = s
        }
        state.launches += 1
        if let marker = try? String(contentsOf: markerURL, encoding: .utf8) {
            state.crashMarkers.append(marker)
            if state.crashMarkers.count > 10 { state.crashMarkers.removeFirst() }
            add("crash-marker", "the previous launch ended during: \(marker)")
            clearMarker()
        }
        add("launch", "#\(state.launches)")
    }

    func add(_ kind: String, _ detail: String) {
        state.events.append(Event(at: .now, kind: kind, detail: detail))
        if state.events.count > Self.maxEvents { state.events.removeFirst(state.events.count - Self.maxEvents) }
        save()
    }

    func mark(_ id: String, _ mark: Mark) {
        state.marks[id] = mark
        save()
    }

    /// Counted outside the event ring (see `State`).
    func count(_ kind: String) {
        switch kind {
        case "layout": state.layoutChanges += 1
        case "viewer-layout": state.viewerResizes += 1
        case "viewer-canvas": state.canvasRebuilds += 1
        default: break
        }
    }

    /// Records how many windows are open now (keeps the highest).
    func windows(_ open: Int) {
        if open > state.maxWindows { state.maxWindows = open }
        save()
    }

    func set(suspend: SuspendResult) { state.suspend = suspend; save() }
    func set(continued: ContinuedResult) { state.continued = continued; save() }
    func set(pull: PullResult) { state.pull = pull; save() }

    /// A hardware key in the viewer ("right", "left", "x").
    func key(_ input: String) {
        let now = Date()
        if input == "x" { state.keys.toggles += 1 } else { state.keys.arrows += 1 }
        if let last = lastKey, last.input == input {
            let ms = now.timeIntervalSince(last.at) * 1000
            if ms < 250 {
                state.keys.repeats += 1
                state.keys.repeatMs.append((ms * 10).rounded() / 10)
                if state.keys.repeatMs.count > 200 { state.keys.repeatMs.removeFirst() }
            }
        }
        lastKey = (input, now)
        // Saved with the next event (background, layout, test) rather than
        // on every key, which repeats ~30 times a second.
    }

    /// Clears everything except the launch count (checklist "Reset").
    func reset() {
        let launches = state.launches
        state = State()
        state.launches = launches
        add("reset", "M3 data cleared")
    }

    func save() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(state).write(to: url, options: .atomic)
    }

    // MARK: - Crash marker (any thread)

    nonisolated func setMarker(_ step: String) {
        let text = "\(step) (since \(ISO8601DateFormatter().string(from: .now)))"
        try? Data(text.utf8).write(to: markerURL, options: .atomic)
    }

    nonisolated func clearMarker() {
        try? FileManager.default.removeItem(at: markerURL)
    }
}

/// Test 13a: a folder held open across the app going to the background.
struct SuspendResult: Codable, Sendable {
    var at: Date
    var secondsInBackground: Double?
    /// The longest gap between the test's 250 ms checks: shows the app was
    /// really suspended (a few seconds on the Home Screen may not suspend it).
    var longestPauseSeconds: Double?
    /// iOS said protected data became unavailable (screen locked). False
    /// means unknown: the notice comes seconds after the lock, often after
    /// the app is already suspended, and never without a passcode.
    var locked = false
    /// Read through a file handle opened before going away, at an offset
    /// not read before and past the file cache.
    var sameHandle: String
    /// The folder listed again through the URL held across the suspend.
    var listing: String
    /// Another file, untouched before, opened and read after coming back.
    var freshRead: String
    /// Bookmark resolved again first thing after coming back: one result
    /// per attempt (0, 0.25, 0.5, 1, 2 s apart), stopping at the first "ok".
    var bookmarkAttempts: [String]
    /// "running" until it ends, then "came back", "stopped" (Close) or
    /// "timed out" (10 min in the foreground without leaving).
    var outcome: String
}

/// Test 13b: `BGContinuedProcessingTask`, a read job that keeps running
/// after the app goes to the background.
struct ContinuedResult: Codable, Sendable {
    var at: Date
    var registered: Bool
    /// Error domain + code when the system refused the request.
    var submitError: String?
    var started = false
    var startDelayMs: Double?
    var seconds: Double = 0
    var files = 0
    /// Image files in the folder, and how many times the run went through
    /// them (later passes may partly come from the file cache).
    var folderFiles = 0
    var rounds = 0
    /// Files finished while the app was in the background.
    var filesInBackground = 0
    var secondsInBackground: Double = 0
    /// The system (or the person, from the Live Activity) ended it early.
    var expired = false
    var gpuSupported: Bool
    var errors = 0
    /// "running" until it ends, then "done", "expired", "stopped",
    /// "refused", "never started" or "no files".
    var outcome: String
}

/// Test 14: reading over and over until the card is pulled.
struct PullResult: Codable, Sendable {
    var at: Date
    var seconds: Double
    var files: Int
    var megabytes: Double
    /// "read" or "RAW decode" (Core Image reads the file itself).
    var errorStep: String?
    var error: String?
    var errorAfterSeconds: Double?
    /// Longest single step; a pulled card can make a read block.
    var longestStepSeconds: Double
    /// "running" until it ends, then "error", "stopped", "no pull (3 min)"
    /// or "no files".
    var outcome: String
}
