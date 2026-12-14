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
        /// Zoomed in past fit, where swipes wait.
        var zoomedIn = false
        var detailsOpen = false
        /// The AF overlay setting (the tour's own).
        var afOverlay = false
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
        /// The details panel's AF overlay button.
        case afToggle
    }

    /// Where a step happens.
    enum Place: Equatable {
        case grid, viewer
        /// The viewer with its details panel open.
        case details

        func holds(_ o: Observed) -> Bool {
            switch self {
            case .grid: !o.inViewer
            case .viewer: o.inViewer
            case .details: o.inViewer && o.detailsOpen
            }
        }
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
        /// A swipe: the photo has to be at fit first.
        var needsFit = false
        /// Done: `now` differs from `start` the way the step asks.
        let done: @MainActor (_ start: Observed, _ now: Observed) -> Bool
        /// Its end state already true (nothing to do yet): the way to undo it first.
        var undo: (@MainActor (Observed) -> Hint?)? = nil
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
                 gesture: .swipeLeft, target: .photo, place: .viewer, needsFit: true,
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
        Chapter(title: "Details and focus", steps: [
            Step(id: "2.1", hint: "Swipe up for details", why: "The camera’s settings, and both files when there’s a RAW too.",
                 key: "I", gesture: .swipeUp, target: .photo, place: .viewer, needsFit: true,
                 done: { start, now in !start.detailsOpen && now.detailsOpen },
                 undo: { now in now.detailsOpen ? Hint(text: "Swipe down to close details", why: "Then swipe up to open them again.", key: "I", gesture: .swipeDown, target: .photo, detour: true) : nil },
                 // Closed: a fresh start. Open already: closing it first is.
                 restartsAt: { now in !now.detailsOpen }),
            Step(id: "2.2", hint: "Tap AF overlay", why: "Boxes on the photo show where the camera focused.",
                 key: "A", gesture: .tap, target: .afToggle, place: .details,
                 done: { start, now in !start.afOverlay && now.afOverlay },
                 undo: { now in now.afOverlay ? Hint(text: "Tap AF overlay to hide the boxes", why: "Then tap it again to bring them back.", key: "A", gesture: .tap, target: .afToggle, detour: true) : nil },
                 restartsAt: { now in !now.afOverlay }),
            Step(id: "2.3", hint: "Swipe down to close details", why: "Swipe down again for the grid.",
                 key: "I", gesture: .swipeDown, target: .photo, place: .details, needsFit: true,
                 done: { start, now in start.detailsOpen && !now.detailsOpen }),
        ], summary: "You can read a photo’s details and see where the camera focused."),
    ]

    /// The tour's settings as it begins: the focus points start hidden, so
    /// turning them on in chapter 2 shows something.
    static func prepare(_ settings: AppSettings) {
        settings.showAFOverlay = false
    }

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
        let o = last
        if step.place.holds(o) {
            if step.needsFit && o.zoomedIn { return Self.toFit }
            if let undo = step.undo?(o) { return undo }
            return Hint(text: step.hint, why: step.why, key: step.key, gesture: step.gesture, target: step.target, detour: false)
        }
        // Off the step's screen: point the way back, don't stall.
        if step.place != .grid, !o.inViewer {
            return Hint(text: "Tap a photo", why: nil, key: nil, gesture: .tap, target: .firstTile, detour: true)
        }
        // Every way back from the viewer is a swipe.
        if o.zoomedIn { return Self.toFit }
        return step.place == .grid
            ? Hint(text: "Swipe down for the grid", why: nil, key: nil, gesture: .swipeDown, target: .photo, detour: true)
            : Hint(text: "Swipe up for details", why: nil, key: "I", gesture: .swipeUp, target: .photo, detour: true)
    }

    /// Zoomed in, swipes wait: back to fit first.
    private static let toFit = Hint(text: "Double-tap to fit", why: "Swipes wait while it’s zoomed.", key: "Space",
                                    gesture: .doubleTap, target: .photo, detour: true)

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
