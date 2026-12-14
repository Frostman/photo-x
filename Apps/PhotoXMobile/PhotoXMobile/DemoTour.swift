import Foundation
import Observation

/// The guided tour over the demo shoot (style B: hints, nothing dims). A
/// step is done when the app's own state changes the way the step asks,
/// measured from the moment the step began: a gesture or a key both count,
/// and a step whose end state was already true can't skip itself. (Hints
/// name touch gestures; VoiceOver wording for them is still to come.)
/// Lives on the window that runs the demo and goes with it.
@MainActor @Observable
final class DemoTour {
    /// What the steps watch, read from the window each time it changes.
    struct Observed: Equatable {
        var inViewer = false
        /// The viewer's photo (its place in the shoot).
        var photo: Int?
        /// The viewer's zoom, 100 = one photo pixel per screen pixel.
        var zoomPercent: Int?
        var detailsOpen = false
    }

    enum Gesture: Equatable {
        case tap, doubleTap, swipeLeft, swipeUp, swipeDown

        /// The SF Symbol the hint's label leads with.
        var symbol: String {
            switch self {
            case .tap: "hand.tap"
            case .doubleTap: "hand.tap"
            case .swipeLeft: "hand.draw"
            case .swipeUp: "arrow.up"
            case .swipeDown: "arrow.down"
            }
        }
    }

    /// What a hint points at; the views mark themselves (`tourTarget`).
    enum Target: Hashable {
        /// The first photo in the grid.
        case firstTile
        /// The photo in the viewer (gestures anywhere on it).
        case photo
    }

    /// Where a step happens.
    enum Place: Equatable {
        case grid, viewer

        func holds(_ o: Observed) -> Bool { self == .viewer ? o.inViewer : !o.inViewer }
    }

    struct Step: Equatable {
        /// "1.2": chapter and step, for tests and the snapshot.
        let id: String
        let hint: String
        /// One more line, only where something needs explaining.
        let why: String?
        /// The same on a keyboard (iPad).
        let key: String?
        let gesture: Gesture
        let target: Target
        let place: Place
        /// Done: `now` differs from `start` the way the step asks.
        let done: @MainActor (_ start: Observed, _ now: Observed) -> Bool
        /// A state that counts as a fresh start (e.g. zoomed back out), or
        /// that isn't a start at all yet (nil: any state is).
        var restartsAt: (@MainActor (Observed) -> Bool?)? = nil

        static func == (a: Step, b: Step) -> Bool { a.id == b.id }
    }

    struct Chapter {
        let title: String
        let steps: [Step]
        /// The chapter-end card's line.
        let summary: String
    }

    /// What's on screen: a step's hint, or the one that gets back to its place.
    struct Hint: Equatable {
        let text: String
        let why: String?
        let key: String?
        let gesture: Gesture
        let target: Target
        /// Not the step itself: the way back to where it happens.
        let detour: Bool
    }

    enum Phase: Equatable {
        case step(chapter: Int, step: Int)
        case chapterDone(Int)
    }

    static let chapters: [Chapter] = [
        Chapter(title: "Look around", steps: [
            Step(id: "1.1", hint: "Tap a photo", why: nil, key: nil, gesture: .tap, target: .firstTile, place: .grid,
                 done: { _, now in now.inViewer }),
            Step(id: "1.2", hint: "Swipe left for the next photo", why: "Swipe right goes back.", key: "→",
                 gesture: .swipeLeft, target: .photo, place: .viewer,
                 done: { start, now in now.photo != nil && now.photo != start.photo }),
            Step(id: "1.3", hint: "Double-tap to zoom to 100%", why: "Double-tap again to fit. Swipes wait while it’s zoomed.",
                 key: nil, gesture: .doubleTap, target: .photo, place: .viewer,
                 done: { start, now in (now.zoomPercent ?? 0) >= 100 && (start.zoomPercent ?? 0) > 0 && (start.zoomPercent ?? 0) < 100 },
                 // No zoom yet (the photo still loading): not a start. Below 100%: a fresh one.
                 restartsAt: { now in
                     guard let zoom = now.zoomPercent, zoom > 0 else { return nil }
                     return zoom < 100
                 }),
        ], summary: "You can open a photo, flip through the shoot and check it at 100%."),
    ]

    private(set) var phase: Phase = .step(chapter: 0, step: 0)
    /// The window's state when the current step began (nil: not in its place yet).
    private var start: Observed?
    private var last = Observed()

    var step: Step? {
        guard case .step(let c, let s) = phase else { return nil }
        return Self.chapters[c].steps[s]
    }

    var chapterTitle: String {
        switch phase {
        case .step(let c, _), .chapterDone(let c): Self.chapters[c].title
        }
    }

    /// "2/3" within the chapter.
    var progress: String? {
        guard case .step(let c, let s) = phase else { return nil }
        return "\(s + 1)/\(Self.chapters[c].steps.count)"
    }

    /// The hint to show now (nil between steps).
    var hint: Hint? {
        guard let step else { return nil }
        if step.place.holds(last) {
            return Hint(text: step.hint, why: step.why, key: step.key, gesture: step.gesture, target: step.target, detour: false)
        }
        // Off the step's screen: point the way back, don't stall.
        return step.place == .viewer
            ? Hint(text: "Tap a photo", why: nil, key: nil, gesture: .tap, target: .firstTile, detour: true)
            : Hint(text: "Swipe down for the grid", why: nil, key: nil, gesture: .swipeDown, target: .photo, detour: true)
    }

    /// For tests and the snapshot: "1.2", or "done:1" at a chapter's end.
    var stateID: String {
        switch phase {
        case .step(let c, let s): Self.chapters[c].steps[s].id
        case .chapterDone(let c): "done:\(c + 1)"
        }
    }

    /// Called whenever the window's state changes.
    func observe(_ now: Observed) {
        last = now
        guard let step else { return }
        // Done first: finishing a step often leaves its screen (tapping a
        // photo leaves the grid).
        if let start, step.done(start, now) {
            advance()
            return
        }
        guard step.place.holds(now) else {
            start = nil
            return
        }
        if let restarts = step.restartsAt {
            switch restarts(now) {
            case nil: start = nil          // not a start yet
            case true?: start = now        // a fresh start
            case false?: if start == nil { start = now }
            }
        } else if start == nil {
            start = now
        }
    }

    private func advance() {
        guard case .step(let c, let s) = phase else { return }
        start = nil
        if s + 1 < Self.chapters[c].steps.count {
            phase = .step(chapter: c, step: s + 1)
            observe(last)
        } else {
            phase = .chapterDone(c)
        }
    }

    /// Whether a chapter follows the one just done.
    var hasNextChapter: Bool {
        guard case .chapterDone(let c) = phase else { return false }
        return c + 1 < Self.chapters.count
    }

    /// From a chapter's end card to the next chapter.
    func nextChapter() {
        guard case .chapterDone(let c) = phase, c + 1 < Self.chapters.count else { return }
        phase = .step(chapter: c + 1, step: 0)
        start = nil
        observe(last)
    }
}
