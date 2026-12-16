import Foundation
import Observation
import PhotoXModel
import PhotoXSidecar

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
        /// Zoomed in past fit, where swipes pan the photo.
        var zoomedIn = false
        var detailsOpen = false
        /// The AF overlay setting (the tour's own).
        var afOverlay = false
        /// The viewer's photo is a burst frame.
        var inBurst = false
        /// Frames "Reject N other frames" would reject from the viewer's photo.
        var burstRest = 0
        var filterBarOpen = false
        /// The filter shows 5★ photos.
        var fiveStars = false
        var exportOpen = false
        /// Score changes made in this window during the tour.
        var scored = Scored()
        /// The viewer's photo's score, and the stars a tap on ★ sets.
        var score: Score?
        var tapStars = 3
        /// The color a tap on the label dot sets.
        var tapLabel = ColorLabel.green
        /// "Reject N other frames" is under way (frame by frame).
        var rejectingRest = false
        /// Photos the grid shows (Export needs one).
        var shown = 0
    }

    /// The tour's record of score changes: how many, and the last one.
    struct Scored: Equatable {
        enum Kind: Equatable {
            /// A tap on ★ (the default rating).
            case star
            /// A value from ★'s list, or keys 1–5.
            case rating(Int)
            case reject, unreject, clear
            /// A color, by tap, list or key.
            case label
            /// "Reject N other frames" (G).
            case rejectRest
        }

        private(set) var count = 0
        private(set) var last: Kind?
        /// Presses that changed nothing (the photo had it already): how
        /// many, and the last.
        private(set) var unchanged = 0
        private(set) var lastUnchanged: Kind?

        mutating func record(_ kind: Kind) {
            count += 1
            last = kind
        }

        mutating func recordUnchanged(_ kind: Kind) {
            unchanged += 1
            lastUnchanged = kind
        }

        /// The last press since `start` that changed nothing, if any.
        func unchangedSince(_ start: Scored) -> Kind? {
            unchanged > start.unchanged ? lastUnchanged : nil
        }

        /// A change since `start` whose kind `matches`.
        func since(_ start: Scored, _ matches: (Kind) -> Bool) -> Bool {
            count > start.count && last.map(matches) == true
        }

        static func kind(_ action: ScoreAction) -> Kind {
            switch action {
            case .starTap: .star
            case .setRating(let r): .rating(r.stars)
            case .rejectTap: .reject
            case .unreject: .unreject
            case .clearRating: .clear
            case .labelTap, .setLabel: .label
            }
        }
    }

    enum Gesture: Equatable {
        case tap, doubleTap, swipeLeft, swipeUp, swipeDown
        /// A long press (a button's list of values).
        case hold
        /// Along the filmstrip.
        case drag
        /// A key on a keyboard.
        case key

        /// The SF Symbol the hint's label leads with.
        var symbol: String {
            switch self {
            case .tap, .doubleTap: "hand.tap"
            case .hold: "hand.tap.fill"
            case .swipeLeft, .drag: "hand.draw"
            case .swipeUp: "arrow.up"
            case .swipeDown: "arrow.down"
            case .key: "keyboard"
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
        /// The viewer's rating buttons, on the screen's edge.
        case starButton, labelButton, rejectButton
        case filmstrip
        /// The grid header's buttons and the filter bar's 5★.
        case filterButton, fiveStars, exportButton

        /// A button on the screen's side: the label goes beside it.
        var onEdge: Bool { self == .starButton || self == .labelButton || self == .rejectButton }

        /// Its accessibility ID, for the targets that can be items in the
        /// iPhone Duo's column.
        var columnID: String? {
            switch self {
            case .exportButton: "grid.export"
            case .filterButton: "grid.filter"
            case .labelButton: "rating.label"
            case .starButton: "rating.star"
            case .rejectButton: "rating.reject"
            default: nil
            }
        }
    }

    /// Where a step happens.
    enum Place: Equatable {
        case grid, viewer
        /// The viewer with its details panel open.
        case details
        /// The grid with its filter bar open.
        case filterBar

        func holds(_ o: Observed) -> Bool {
            switch self {
            case .grid: !o.inViewer
            case .viewer: o.inViewer
            case .details: o.inViewer && o.detailsOpen
            case .filterBar: !o.inViewer && o.filterBarOpen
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
        /// Nothing to do yet (its end state already true, or the wrong
        /// photo): the way to get there first.
        var undo: (@MainActor (Observed) -> Hint?)? = nil
        /// A state that counts as a fresh start (e.g. zoomed back out), or
        /// that isn't a start at all yet (nil: any state is).
        var restartsAt: (@MainActor (Observed) -> Bool?)? = nil
        /// Already where the step leads (a place to get to): it's done.
        var doneIfThere: (@MainActor (Observed) -> Bool)? = nil
        /// A press since the step began changed nothing (`kind`, the photo
        /// had it already): what to say, if anything.
        var unchanged: (@MainActor (_ kind: Scored.Kind, _ now: Observed) -> Hint?)? = nil

        static func == (a: Step, b: Step) -> Bool { a.id == b.id }
    }

    struct Chapter {
        let title: String
        let steps: [Step]
        /// A few words on what it's about, on the card before it.
        let intro: String
        /// Offered at the end, not part of the run (the keys, with a keyboard).
        var extra = false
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
        /// Before chapter 1: its card, with Start.
        case intro
        case step(chapter: Int, step: Int)
        case chapterDone(Int)
    }

    /// A score step on a photo that already has what it asks for.
    private static func another(_ text: String) -> Hint {
        Hint(text: text, why: "Swipe left for another photo.", key: "→", gesture: .swipeLeft, target: .photo, detour: true)
    }

    private static let toBurst = Hint(text: "Drag the filmstrip to a burst", why: "Blue bars mark bursts.", key: "⌘→",
                                      gesture: .drag, target: .filmstrip, detour: true)
    private static let burstCulled = Hint(text: "This burst is culled already", why: "Drag on to another burst.", key: "⌘→",
                                          gesture: .drag, target: .filmstrip, detour: true)

    static let chapters: [Chapter] = [
        Chapter(title: "Look around", steps: [
            Step(id: "1.1", hint: "Tap a photo", why: nil, key: nil, gesture: .tap, target: .firstTile, place: .grid,
                 done: { _, now in now.inViewer }),
            Step(id: "1.2", hint: "Swipe left for the next photo", why: "Swipe right goes back.", key: "→",
                 gesture: .swipeLeft, target: .photo, place: .viewer, needsFit: true,
                 done: { start, now in now.photo != nil && now.photo != start.photo }),
            Step(id: "1.3", hint: "Double-tap to zoom to 100%", why: "Double-tap again to fit. While zoomed in, swipes pan the photo.",
                 key: nil, gesture: .doubleTap, target: .photo, place: .viewer,
                 done: { start, now in (now.zoomPercent ?? 0) >= 100 && (start.zoomPercent ?? 0) > 0 && (start.zoomPercent ?? 0) < 100 },
                 // No zoom yet (the photo still loading): not a start. Below 100%: a fresh one.
                 restartsAt: { now in
                     guard let zoom = now.zoomPercent, zoom > 0 else { return nil }
                     return zoom < 100
                 },
                 // At fit and 100% or more (a big external display): a
                 // double-tap can't zoom further, the photo is there already.
                 doneIfThere: { now in !now.zoomedIn && (now.zoomPercent ?? 0) >= 100 }),
        ], intro: "Open a photo, navigate, zoom in."),
        Chapter(title: "Details and focus", steps: [
            Step(id: "2.1", hint: "Swipe up for details", why: "The camera’s settings, and both files when there’s a RAW too.",
                 key: "I", gesture: .swipeUp, target: .photo, place: .viewer, needsFit: true,
                 done: { start, now in !start.detailsOpen && now.detailsOpen },
                 undo: { now in now.detailsOpen ? Hint(text: "Swipe down to close details", why: "Then swipe up to open them again.", key: "I", gesture: .swipeDown, target: .photo, detour: true) : nil },
                 // Closed: a fresh start. Open already: closing it first is.
                 restartsAt: { now in !now.detailsOpen }),
            Step(id: "2.2", hint: "Tap AF overlay", why: "Boxes and circles on the photo show the actual autofocus points.",
                 key: "A", gesture: .tap, target: .afToggle, place: .details,
                 done: { start, now in !start.afOverlay && now.afOverlay },
                 undo: { now in now.afOverlay ? Hint(text: "Tap AF overlay to hide the marks", why: "Then tap it again to bring them back.", key: "A", gesture: .tap, target: .afToggle, detour: true) : nil },
                 restartsAt: { now in !now.afOverlay }),
            Step(id: "2.3", hint: "Swipe down to close details", why: "Swipe down again for the grid.",
                 key: "I", gesture: .swipeDown, target: .photo, place: .details, needsFit: true,
                 done: { start, now in start.detailsOpen && !now.detailsOpen }),
        ], intro: "See the camera’s details and show autofocus points."),
        Chapter(title: "Rate and reject", steps: [
            Step(id: "3.1", hint: "Tap ★ to rate", why: "Saved at once in the photo’s .xmp sidecar, which Lightroom and similar apps read too.",
                 key: "1–5", gesture: .tap, target: .starButton, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .star || isRating($0) } },
                 undo: { now in now.score?.rating.stars == now.tapStars ? another("This one has \(now.tapStars)★ already") : nil }),
            Step(id: "3.2", hint: "Hold ★ and pick ★★★★★", why: "Holding a button lists every value.",
                 key: "5", gesture: .hold, target: .starButton, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .rating(5) } },
                 undo: { now in now.score?.rating.stars == 5 ? another("This one has 5★ already") : nil }),
            Step(id: "3.3", hint: "Tap ✕ to reject", why: "On a rejected photo it turns into Unreject.",
                 key: "R", gesture: .tap, target: .rejectButton, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .reject } },
                 undo: { now in now.score?.isRejected == true ? another("This one is rejected already") : nil }),
            Step(id: "3.4", hint: "Hold the dot for a color", why: "A tap sets the color it shows; the list has them all.",
                 key: "⇧1–5", gesture: .hold, target: .labelButton, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .label } },
                 undo: { now in
                     guard now.score?.label == now.tapLabel else { return nil }
                     return Hint(text: "This one is \(SidecarFields.labelName(now.tapLabel)) already", why: "Hold the dot and pick another color.",
                                 key: "⇧1–5", gesture: .hold, target: .labelButton, detour: false)
                 }),
        ], intro: "Stars, rejects and color labels."),
        Chapter(title: "Bursts", steps: [
            Step(id: "4.1", hint: "Drag the filmstrip to a burst", why: "Blue bars mark bursts, like the bird taking off.",
                 key: "⌘→", gesture: .drag, target: .filmstrip, place: .viewer,
                 done: { start, now in now.burstRest > 0 && now.photo != start.photo },
                 undo: { now in now.inBurst && now.burstRest == 0 ? burstCulled : nil },
                 doneIfThere: { now in now.burstRest > 0 }),
            Step(id: "4.2", hint: "Hold ✕ and reject the other frames", why: "This frame stays; starred frames are kept too.",
                 key: "G", gesture: .hold, target: .rejectButton, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .rejectRest } },
                 // Mid-way through rejecting, the count runs down: no hint about it.
                 undo: { now in now.burstRest > 0 || now.rejectingRest ? nil : now.inBurst ? burstCulled : toBurst }),
            Step(id: "4.3", hint: "Swipe down for the grid", why: "The blue bar marks the burst there too.",
                 key: nil, gesture: .swipeDown, target: .photo, place: .viewer, needsFit: true,
                 done: { start, now in start.inViewer && !now.inViewer }),
        ], intro: "Keep a burst’s best frame, reject the rest."),
        Chapter(title: "Find and finish", steps: [
            Step(id: "5.1", hint: "Tap Filter", why: nil, key: nil, gesture: .tap, target: .filterButton, place: .grid,
                 done: { start, now in !start.filterBarOpen && now.filterBarOpen },
                 undo: { now in now.filterBarOpen ? Hint(text: "Tap Filter to hide the bar", why: "Then tap it again.", key: nil, gesture: .tap, target: .filterButton, detour: true) : nil },
                 restartsAt: { now in !now.filterBarOpen }),
            Step(id: "5.2", hint: "Tap 5★ for your best", why: "Only those show now; tap more to add them.",
                 key: nil, gesture: .tap, target: .fiveStars, place: .filterBar,
                 done: { start, now in !start.fiveStars && now.fiveStars },
                 undo: { now in now.fiveStars ? Hint(text: "Tap 5★ to turn it off", why: "Then tap it again.", key: nil, gesture: .tap, target: .fiveStars, detour: true) : nil },
                 restartsAt: { now in !now.fiveStars }),
            Step(id: "5.3", hint: "Tap Export", why: "It copies what the grid shows. The demo stops at its screen.",
                 key: nil, gesture: .tap, target: .exportButton, place: .grid,
                 done: { start, now in !start.exportOpen && now.exportOpen },
                 undo: { now in
                     guard now.shown == 0 else { return nil }
                     return Hint(text: "Nothing shows with this filter", why: "Tap Filter, then turn some off.", key: nil,
                                 gesture: .tap, target: now.filterBarOpen ? .fiveStars : .filterButton, detour: true)
                 }),
        ], intro: "Find your picks and export them."),
        Chapter(title: "Keys", steps: [
            Step(id: "6.1", hint: "Press → for the next photo", why: "← goes back; ⌘→ jumps to the next burst.",
                 key: "→", gesture: .key, target: .photo, place: .viewer,
                 done: { start, now in now.photo != nil && now.photo != start.photo }),
            Step(id: "6.2", hint: "Press 1–5 to rate", why: "0 clears; ⇧1–5 sets a color.",
                 key: "1–5", gesture: .key, target: .photo, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { isRating($0) } },
                 unchanged: { kind, now in
                     guard case .rating(let stars) = kind, stars > 0, now.score?.rating.stars == stars else { return nil }
                     return Hint(text: "This one has \(stars)★ already", why: "Press another of 1–5.", key: "1–5",
                                 gesture: .key, target: .photo, detour: false)
                 }),
            Step(id: "6.3", hint: "Press R to reject", why: "G rejects the rest of a burst.",
                 key: "R", gesture: .key, target: .photo, place: .viewer,
                 done: { start, now in now.scored.since(start.scored) { $0 == .reject } },
                 undo: { now in
                     now.score?.isRejected == true
                         ? Hint(text: "This one is rejected already", why: "Press → for another photo.", key: "→",
                                gesture: .key, target: .photo, detour: true)
                         : nil
                 }),
            Step(id: "6.4", hint: "Press I for details", why: "A shows the autofocus points; Space zooms to 100%.",
                 key: "I", gesture: .key, target: .photo, place: .viewer,
                 done: { start, now in !start.detailsOpen && now.detailsOpen },
                 undo: { now in now.detailsOpen ? Hint(text: "Press I to close details", why: "Then press it again.", key: "I", gesture: .key, target: .photo, detour: true) : nil },
                 restartsAt: { now in !now.detailsOpen }),
        ], intro: "The same from a keyboard.", extra: true),
    ]

    private static func isRating(_ kind: Scored.Kind) -> Bool {
        if case .rating = kind { return true }
        return false
    }

    /// The chapters every tour runs (the keys come after, when offered).
    static let mainChapters = chapters.prefix { !$0.extra }.count

    /// The finish card's lines: how to go on. `device`: "iPhone" or "iPad";
    /// `keys`: say how to see every shortcut (iPad).
    static func finishLines(device: String, keys: Bool) -> [String] {
        ["Open your own folder: a card, a share or this \(device)."]
            + (keys ? ["With a keyboard, press ? for every shortcut."] : [])
            + ["Run it again from Demo on the start screen, or Settings → Demo."]
    }

    /// The tour's settings as it begins: the autofocus points start hidden, so
    /// turning them on in chapter 2 shows something; the viewer stays on
    /// the photo after a rating, so chapter 3's steps follow on one photo
    /// (the next one may already have what a step asks for).
    static func prepare(_ settings: AppSettings) {
        settings.showAFOverlay = false
        settings.nextPhotoAfterRating = false
    }

    private(set) var phase: Phase = .intro
    /// The window's state when the current step began (nil: not in its place yet).
    private var start: Observed?
    private var last = Observed()

    var step: Step? {
        guard case .step(let c, let s) = phase else { return nil }
        return Self.chapters[c].steps[s]
    }

    var chapterTitle: String {
        switch phase {
        case .intro: Self.chapters[0].title
        case .step(let c, _), .chapterDone(let c): Self.chapters[c].title
        }
    }

    /// "2/3" within the chapter.
    var progress: String? {
        guard case .step(let c, let s) = phase else { return nil }
        return "\(s + 1)/\(Self.chapters[c].steps.count)"
    }

    /// The Export screen is over the grid: nothing of the tour shows.
    var covered: Bool { last.exportOpen }

    /// The hint to show now (nil between steps).
    var hint: Hint? {
        guard let step else { return nil }
        let o = last
        if step.place.holds(o) {
            if step.needsFit && o.zoomedIn { return Self.toFit }
            if let undo = step.undo?(o) { return undo }
            if let start, let kind = o.scored.unchangedSince(start.scored), let said = step.unchanged?(kind, o) { return said }
            return Hint(text: step.hint, why: step.why, key: step.key, gesture: step.gesture, target: step.target, detour: false)
        }
        // Off the step's screen: point the way back, don't stall.
        switch step.place {
        case .viewer, .details:
            if !o.inViewer { return Self.tapAPhoto }
            // Every way from the viewer's photo is a swipe.
            if o.zoomedIn { return Self.toFit }
            return Hint(text: "Swipe up for details", why: nil, key: "I", gesture: .swipeUp, target: .photo, detour: true)
        case .grid, .filterBar:
            if o.inViewer {
                if o.zoomedIn { return Self.toFit }
                return Hint(text: "Swipe down for the grid", why: nil, key: nil, gesture: .swipeDown, target: .photo, detour: true)
            }
            return Hint(text: "Tap Filter", why: nil, key: nil, gesture: .tap, target: .filterButton, detour: true)
        }
    }

    private static let tapAPhoto = Hint(text: "Tap a photo", why: nil, key: nil, gesture: .tap, target: .firstTile, detour: true)

    /// Zoomed in, swipes pan: back to fit first.
    private static let toFit = Hint(text: "Double-tap to fit", why: "While zoomed in, swipes pan the photo.", key: "Space",
                                    gesture: .doubleTap, target: .photo, detour: true)

    /// For tests and the snapshot: "1.2", "done:1" at a chapter's end, or
    /// "intro" on chapter 1's card.
    var stateID: String {
        switch phase {
        case .intro: "intro"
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
        if start != nil, step.doneIfThere?(now) == true { advance() }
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

    /// A card is up: chapter 1's, or the one after a chapter.
    var showsCard: Bool {
        switch phase {
        case .intro, .chapterDone: true
        case .step: false
        }
    }

    /// Whether a chapter of the run follows (chapter 1 on its card, or the next one).
    var hasNextChapter: Bool {
        if phase == .intro { return true }
        guard case .chapterDone(let c) = phase else { return false }
        return c + 1 < Self.mainChapters
    }

    /// The run is over: the finish card (after the last chapter, or the keys).
    var finished: Bool {
        guard case .chapterDone(let c) = phase else { return false }
        return c + 1 >= Self.mainChapters
    }

    /// The keys chapter can follow (the card offers it with a keyboard).
    var canTryKeys: Bool {
        guard case .chapterDone(let c) = phase else { return false }
        return c + 1 == Self.mainChapters && c + 1 < Self.chapters.count
    }

    /// The chapter the card leads to (nil at the end).
    var nextChapterIndex: Int? {
        if phase == .intro { return 0 }
        guard case .chapterDone(let c) = phase, c + 1 < Self.mainChapters else { return nil }
        return c + 1
    }

    /// From a chapter's card to that chapter (or the keys).
    func nextChapter() {
        if phase == .intro {
            phase = .step(chapter: 0, step: 0)
            start = nil
            observe(last)
            return
        }
        guard case .chapterDone(let c) = phase, c + 1 < Self.chapters.count else { return }
        phase = .step(chapter: c + 1, step: 0)
        start = nil
        observe(last)
    }
}
