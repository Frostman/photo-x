import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The tour's steps follow the window's state: done only by a change made
/// after the step began, and a step off its screen points the way back.
@MainActor
struct DemoTourTests {
    typealias O = DemoTour.Observed
    static let grid = O()
    static func viewer(_ photo: Int, zoom: Int = 37, zoomedIn: Bool = false, details: Bool = false, af: Bool = false) -> O {
        O(inViewer: true, photo: photo, zoomPercent: zoom, zoomedIn: zoomedIn, detailsOpen: details, afOverlay: af)
    }

    /// A tour past chapter 1's card, at 1.1.
    static func started() -> DemoTour {
        let tour = DemoTour()
        tour.nextChapter()
        return tour
    }

    /// The tour opens on chapter 1's card; Start begins 1.1, and nothing
    /// before that moves it on.
    @Test func theTourOpensOnChapterOnesCard() {
        let tour = DemoTour()
        #expect(tour.stateID == "intro" && tour.showsCard && tour.hint == nil)
        #expect(tour.nextChapterIndex == 0 && tour.hasNextChapter && !tour.finished && !tour.canTryKeys)
        #expect(tour.chapterTitle == "Look around")
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0))
        #expect(tour.stateID == "intro", "the card waits for Start")
        tour.nextChapter()
        #expect(tour.stateID == "1.1" && !tour.showsCard)
    }

    /// A tour at the start of chapter 2, its photo still at 100% from 1.3.
    static func atChapterTwo() -> DemoTour {
        let tour = Self.started()
        tour.observe(grid)
        tour.observe(viewer(0))
        tour.observe(viewer(1))
        tour.observe(viewer(1, zoom: 100, zoomedIn: true))
        tour.nextChapter()
        return tour
    }

    @Test func chapterOneFollowsTapSwipeAndZoom() {
        let tour = Self.started()
        #expect(tour.stateID == "1.1")
        tour.observe(Self.grid)
        #expect(tour.hint?.text == "Tap a photo" && tour.hint?.detour == false)
        tour.observe(Self.viewer(0))
        #expect(tour.stateID == "1.2", "opening a photo finishes 1.1")
        tour.observe(Self.viewer(0))
        #expect(tour.stateID == "1.2", "nothing changed yet")
        tour.observe(Self.viewer(1))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 100))
        #expect(tour.stateID == "done:1")
        #expect(tour.hint == nil && tour.hasNextChapter)
    }

    @Test func chapterTwoFollowsDetailsAFAndClose() {
        let tour = Self.atChapterTwo()
        #expect(tour.stateID == "2.1" && tour.chapterTitle == "Details and focus")
        // Still at 100% from chapter 1: swipes wait, so first back to fit.
        #expect(tour.hint?.text == "Double-tap to fit" && tour.hint?.detour == true)
        tour.observe(Self.viewer(1))
        #expect(tour.hint?.text == "Swipe up for details" && tour.hint?.detour == false)
        tour.observe(Self.viewer(1, details: true))
        #expect(tour.stateID == "2.2")
        #expect(tour.hint?.target == .afToggle)
        tour.observe(Self.viewer(1, details: true, af: true))
        #expect(tour.stateID == "2.3")
        #expect(tour.hint?.gesture == .swipeDown)
        tour.observe(Self.viewer(1, details: false, af: true))
        #expect(tour.stateID == "done:2")
        #expect(tour.hasNextChapter)
    }

    /// A tour at the start of chapter 3, its state then `at`.
    static func atChapterThree(_ at: O) -> DemoTour {
        let tour = atChapterTwo()
        tour.observe(viewer(1))
        tour.observe(viewer(1, details: true))
        tour.observe(viewer(1, details: true, af: true))
        tour.observe(viewer(1, af: true))
        #expect(tour.stateID == "done:2")
        tour.observe(at)
        tour.nextChapter()
        return tour
    }

    /// Chapters 3 and 4 done the plain way; returns the state at the end.
    static func throughChapterFour(_ tour: DemoTour) -> O {
        var o = O(inViewer: true, photo: 1)
        tour.observe(o)
        for k in [DemoTour.Scored.Kind.star, .rating(5), .reject, .label] {
            o.scored.record(k)
            tour.observe(o)
        }
        tour.nextChapter()
        o.inBurst = true; o.burstRest = 2; o.photo = 12
        tour.observe(o)
        o.scored.record(.rejectRest); o.burstRest = 0
        tour.observe(o)
        o = O(scored: o.scored)
        tour.observe(o)
        #expect(tour.stateID == "done:4")
        tour.nextChapter()
        return o
    }

    /// The viewer after `kinds` score changes.
    static func scored(_ photo: Int, _ kinds: [DemoTour.Scored.Kind], burst: Bool = false, rest: Int = 0) -> O {
        var o = viewer(photo, af: true)
        for k in kinds { o.scored.record(k) }
        o.inBurst = burst
        o.burstRest = rest
        return o
    }

    @Test func chapterThreeRatesRejectsAndLabels() {
        let tour = Self.atChapterThree(Self.scored(1, []))
        #expect(tour.stateID == "3.1" && tour.hint?.target == .starButton)
        tour.observe(Self.scored(2, [.star]))
        #expect(tour.stateID == "3.2" && tour.hint?.gesture == .hold)
        tour.observe(Self.scored(3, [.star, .rating(4)]))
        #expect(tour.stateID == "3.2", "four stars isn't the step")
        tour.observe(Self.scored(4, [.star, .rating(4), .rating(5)]))
        #expect(tour.stateID == "3.3" && tour.hint?.target == .rejectButton)
        tour.observe(Self.scored(5, [.star, .rating(4), .rating(5), .reject]))
        #expect(tour.stateID == "3.4" && tour.hint?.target == .labelButton)
        tour.observe(Self.scored(5, [.star, .rating(4), .rating(5), .reject, .label]))
        #expect(tour.stateID == "done:3" && tour.hasNextChapter)
    }

    /// On a photo that already has what the step asks for, the hint says
    /// to go to another.
    @Test func chapterThreeOnAPhotoThatHasItAlready() {
        var five = Self.scored(2, [.star])
        five.score = Score(rating: Rating(5)!)
        let tour = Self.atChapterThree(Self.scored(1, []))
        var three = Self.scored(1, [])
        three.score = Score(rating: Rating(3)!)
        tour.observe(three)
        #expect(tour.stateID == "3.1" && tour.hint?.text == "This one has 3★ already" && tour.hint?.detour == true)
        tour.observe(five)
        #expect(tour.stateID == "3.2" && tour.hint?.text == "This one has 5★ already")
        var rejected = Self.scored(3, [.star])
        rejected.score = Score(isRejected: true)
        tour.observe(rejected)
        tour.observe(Self.scored(3, [.star, .rating(5)]))
        #expect(tour.stateID == "3.3")
        tour.observe(rejected)
        #expect(tour.hint?.text == "This one is rejected already")
    }

    /// 3.4 on a photo that already has the color a tap sets: the hint
    /// says so; a real change still finishes the step.
    @Test func theLabelStepOnAPhotoThatHasTheColorAlready() {
        let tour = Self.atChapterThree(Self.scored(5, []))
        tour.observe(Self.scored(5, [.star]))
        tour.observe(Self.scored(5, [.star, .rating(5)]))
        var o = Self.scored(5, [.star, .rating(5), .reject])
        o.score = Score(label: .green, isRejected: true)
        tour.observe(o)
        #expect(tour.stateID == "3.4")
        #expect(tour.hint?.text == "This one is Green already" && tour.hint?.detour == false && tour.hint?.target == .labelButton,
                "still the step: its count shows")
        o.tapLabel = .red
        tour.observe(o)
        #expect(tour.hint?.text == "Hold the dot for a color" && tour.hint?.detour == false, "a tap sets Red")
        o.scored.record(.label)
        tour.observe(o)
        #expect(tour.stateID == "done:3")
    }

    /// 6.2 on a rated photo: the step's own hint until a press changes
    /// nothing (that rating already), then it says so, still as the step;
    /// 6.3 on a rejected photo points to another. A real change still
    /// finishes each step.
    @Test func theKeyStepsOnAPhotoThatHasItAlready() {
        let tour = Self.atChapterThree(O())
        var o = Self.throughChapterFour(tour)
        o.filterBarOpen = true; tour.observe(o)
        o.fiveStars = true; tour.observe(o)
        o.exportOpen = true; tour.observe(o)
        o.exportOpen = false; tour.observe(o)
        tour.nextChapter()
        o.inViewer = true; o.photo = 3; tour.observe(o)
        o.scored.recordUnchanged(.rating(5))   // before the step: doesn't count
        o.photo = 4; o.score = Score(rating: Rating(5)!); tour.observe(o)
        #expect(tour.stateID == "6.2")
        #expect(tour.hint?.text == "Press 1–5 to rate" && tour.hint?.detour == false, "nothing pressed yet")
        o.scored.recordUnchanged(.rating(5)); tour.observe(o)
        #expect(tour.hint?.text == "This one has 5★ already" && tour.hint?.why == "Press another of 1–5."
                && tour.hint?.detour == false && tour.hint?.gesture == .key)
        o.photo = 6; o.score = Score(); tour.observe(o)
        #expect(tour.hint?.text == "Press 1–5 to rate", "another photo, without that rating")
        o.scored.record(.rating(3)); o.score = Score(rating: Rating(3)!); tour.observe(o)
        #expect(tour.stateID == "6.3")
        o.score = Score(isRejected: true); tour.observe(o)
        #expect(tour.hint?.text == "This one is rejected already" && tour.hint?.key == "→" && tour.hint?.detour == true)
        o.photo = 5; o.score = Score(); tour.observe(o)
        #expect(tour.hint?.text == "Press R to reject" && tour.hint?.detour == false)
        o.scored.record(.reject); tour.observe(o)
        #expect(tour.stateID == "6.4")
    }

    /// A score change made before the step began doesn't count for it.
    @Test func aScoreFromBeforeTheStepDoesntCount() {
        let tour = Self.atChapterThree(Self.scored(1, [.star]))
        #expect(tour.stateID == "3.1")
        tour.observe(Self.scored(2, [.star]))
        #expect(tour.stateID == "3.1", "the tap before the chapter began")
        tour.observe(Self.scored(2, [.star, .rating(2)]))
        #expect(tour.stateID == "3.2", "a key's rating counts as well")
    }

    @Test func chapterFourFindsABurstWithFramesToReject() {
        let tour = Self.atChapterThree(Self.scored(4, []))
        tour.observe(Self.scored(4, [.star]))
        tour.observe(Self.scored(4, [.star, .rating(5)]))
        tour.observe(Self.scored(4, [.star, .rating(5), .reject]))
        tour.observe(Self.scored(4, [.star, .rating(5), .reject, .label]))
        #expect(tour.stateID == "done:3")
        tour.nextChapter()
        let base: [DemoTour.Scored.Kind] = [.star, .rating(5), .reject, .label]
        #expect(tour.stateID == "4.1" && tour.hint?.target == .filmstrip)
        // A burst with nothing left to reject: on to another.
        tour.observe(Self.scored(5, base, burst: true, rest: 0))
        #expect(tour.stateID == "4.1" && tour.hint?.text == "This burst is culled already")
        tour.observe(Self.scored(12, base, burst: true, rest: 3))
        #expect(tour.stateID == "4.2" && tour.hint?.target == .rejectButton)
        // Moved off the burst: back to it first.
        tour.observe(Self.scored(16, base))
        #expect(tour.hint?.text == "Drag the filmstrip to a burst" && tour.hint?.detour == true)
        tour.observe(Self.scored(12, base, burst: true, rest: 3))
        tour.observe(Self.scored(12, base + [.rejectRest], burst: true, rest: 0))
        #expect(tour.stateID == "4.3" && tour.hint?.gesture == .swipeDown)
        var grid = O()
        for k in base + [.rejectRest] { grid.scored.record(k) }
        tour.observe(grid)
        #expect(tour.stateID == "done:4" && tour.hasNextChapter)
    }

    /// Already on a burst with frames to reject when chapter 4 begins:
    /// 4.1 is done; mid-way through rejecting there's no "culled" hint.
    @Test func chapterFourFromABurstAndWhileRejecting() {
        let tour = Self.atChapterThree(O())
        var o = O(inViewer: true, photo: 1)
        tour.observe(o)
        for k in [DemoTour.Scored.Kind.star, .rating(5), .reject, .label] {
            o.scored.record(k)
            tour.observe(o)
        }
        o.photo = 12; o.inBurst = true; o.burstRest = 3
        tour.observe(o)
        tour.nextChapter()
        #expect(tour.stateID == "4.2", "already on the bird's burst")
        o.rejectingRest = true; o.burstRest = 0
        tour.observe(o)
        #expect(tour.stateID == "4.2" && tour.hint?.detour == false, "no culled hint mid-way")
        o.rejectingRest = false; o.scored.record(.rejectRest)
        tour.observe(o)
        #expect(tour.stateID == "4.3")
    }

    @Test func exportWithNothingShownSaysSo() {
        let tour = Self.atChapterThree(O())
        var o = Self.throughChapterFour(tour)
        o.shown = 42
        o.filterBarOpen = true; tour.observe(o)
        o.fiveStars = true; o.shown = 0; tour.observe(o)
        #expect(tour.stateID == "5.3" && tour.hint?.text == "Nothing shows with this filter")
        o.shown = 2; tour.observe(o)
        #expect(tour.hint?.target == .exportButton && tour.hint?.detour == false)
    }

    @Test func chapterFiveFiltersAndExportsThenFinishes() {
        let tour = Self.atChapterThree(O())
        var o = Self.throughChapterFour(tour)
        o.shown = 2

        #expect(tour.stateID == "5.1" && tour.hint?.target == .filterButton)
        o.filterBarOpen = true
        tour.observe(o)
        #expect(tour.stateID == "5.2" && tour.hint?.target == .fiveStars)
        // The bar closed again: back to Filter.
        o.filterBarOpen = false
        tour.observe(o)
        #expect(tour.hint?.text == "Tap Filter" && tour.hint?.detour == true)
        o.filterBarOpen = true
        tour.observe(o)
        o.fiveStars = true
        tour.observe(o)
        #expect(tour.stateID == "5.3" && tour.hint?.target == .exportButton)
        o.exportOpen = true
        tour.observe(o)
        #expect(tour.stateID == "done:5" && tour.finished && !tour.hasNextChapter && tour.canTryKeys)
        #expect(tour.covered, "under the Export screen")
        o.exportOpen = false
        tour.observe(o)
        #expect(!tour.covered)
    }

    @Test func theKeysChapterAfterTheEnd() {
        let tour = Self.atChapterThree(O())
        var o = Self.throughChapterFour(tour)
        o.filterBarOpen = true; tour.observe(o)
        o.fiveStars = true; tour.observe(o)
        o.exportOpen = true; tour.observe(o)
        o.exportOpen = false; tour.observe(o)
        #expect(tour.canTryKeys)
        tour.nextChapter()
        #expect(tour.stateID == "6.1" && tour.hint?.text == "Tap a photo", "the keys work in the viewer")
        o.inViewer = true; o.photo = 3; tour.observe(o)
        o.photo = 4; tour.observe(o)
        #expect(tour.stateID == "6.2" && tour.hint?.gesture == .key)
        o.scored.record(.rating(3)); tour.observe(o)
        o.scored.record(.reject); tour.observe(o)
        #expect(tour.stateID == "6.4")
        o.detailsOpen = true; tour.observe(o)
        #expect(tour.stateID == "done:6" && tour.finished && !tour.canTryKeys)
    }

    @Test func chapterTwoPointsBackToTheDetailsAndThePhoto() {
        let tour = Self.atChapterTwo()
        tour.observe(Self.viewer(1))
        tour.observe(Self.viewer(1, details: true))
        #expect(tour.stateID == "2.2")
        // Details closed: the way back is a swipe up; in the grid, a tap.
        tour.observe(Self.viewer(1))
        #expect(tour.hint?.text == "Swipe up for details" && tour.hint?.detour == true)
        tour.observe(Self.grid)
        #expect(tour.hint?.text == "Tap a photo" && tour.hint?.detour == true)
        tour.observe(Self.viewer(4))
        tour.observe(Self.viewer(4, details: true))
        #expect(tour.stateID == "2.2" && tour.hint?.detour == false)
        tour.observe(Self.viewer(4, details: true, af: true))
        #expect(tour.stateID == "2.3")
        // Zoomed in with details open: swipes wait.
        tour.observe(Self.viewer(4, zoom: 100, zoomedIn: true, details: true, af: true))
        #expect(tour.hint?.text == "Double-tap to fit")
    }

    /// Details or the AF overlay already on when their step begins: the
    /// step waits for them to go off and on again.
    @Test func chapterTwoStepsAlreadyTrueDontSkipThemselves() {
        // Chapter 1 finished with details and the overlay already on.
        let tour = Self.started()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, details: true, af: true))
        tour.observe(Self.viewer(1, details: true, af: true))
        tour.observe(Self.viewer(1, zoom: 100, details: true, af: true))
        tour.nextChapter()
        #expect(tour.stateID == "2.1")
        tour.observe(Self.viewer(2, details: true, af: true))
        #expect(tour.stateID == "2.1", "details were open before the step")
        #expect(tour.hint?.text == "Swipe down to close details" && tour.hint?.detour == true)
        tour.observe(Self.viewer(2, af: true))
        tour.observe(Self.viewer(2, details: true, af: true))
        #expect(tour.stateID == "2.2")
        tour.observe(Self.viewer(3, details: true, af: true))
        #expect(tour.stateID == "2.2", "the overlay was on before the step")
        #expect(tour.hint?.text == "Tap AF overlay to hide the marks" && tour.hint?.target == .afToggle)
        tour.observe(Self.viewer(3, details: true))
        tour.observe(Self.viewer(3, details: true, af: true))
        #expect(tour.stateID == "2.3")
    }

    /// The tour's own settings start with the focus points hidden.
    @Test func theTourStartsWithTheAFOverlayOff() {
        let settings = AppSettings(defaults: nil)
        #expect(settings.showAFOverlay)
        DemoTour.prepare(settings)
        #expect(!settings.showAFOverlay)
        #expect(!settings.nextPhotoAfterRating, "chapter 3 stays on one photo")
    }

    @Test func offItsScreenAStepPointsTheWayBackAndStartsAgain() {
        let tour = Self.started()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(3))
        #expect(tour.stateID == "1.2")
        tour.observe(Self.grid)
        #expect(tour.hint?.text == "Tap a photo" && tour.hint?.detour == true)
        // Back in the viewer on another photo: that's the new start, not a swipe.
        tour.observe(Self.viewer(7))
        #expect(tour.stateID == "1.2" && tour.hint?.detour == false)
        tour.observe(Self.viewer(8))
        #expect(tour.stateID == "1.3")
    }

    @Test func aStepAlreadyTrueWhenItBeginsDoesntSkipItself() {
        let tour = Self.started()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, zoom: 100, zoomedIn: true))
        tour.observe(Self.viewer(1, zoom: 100, zoomedIn: true))
        #expect(tour.stateID == "1.3", "already at 100%")
        tour.observe(Self.viewer(1, zoom: 100, zoomedIn: true))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 37))
        #expect(tour.stateID == "1.3", "back to fit isn't the step")
        // Zoomed out, the step starts afresh: zooming in again finishes it.
        tour.observe(Self.viewer(1, zoom: 100, zoomedIn: true))
        #expect(tour.stateID == "done:1")
    }

    /// A photo still loading reports no zoom: that's no start, so its
    /// first fit doesn't finish the step.
    @Test func aPhotoStillLoadingIsNoStart() {
        let tour = Self.started()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, zoom: 0))
        tour.observe(Self.viewer(1, zoom: 0))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 37))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 100, zoomedIn: true))
        #expect(tour.stateID == "done:1")
    }

    /// A screen that shows the photo at 100% or more at fit (a big external
    /// display): a double-tap can't zoom further, so 1.3 is done there.
    /// Zoomed in past 100% on a smaller screen it still isn't.
    @Test func aScreenAt100PercentOrMoreAtFitFinishesTheZoomStep() {
        let tour = Self.started()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, zoom: 0))
        tour.observe(Self.viewer(1, zoom: 0))
        #expect(tour.stateID == "1.3", "still loading: no start")
        tour.observe(Self.viewer(1, zoom: 120))
        #expect(tour.stateID == "done:1")

        let small = Self.started()
        small.observe(Self.grid)
        small.observe(Self.viewer(0))
        small.observe(Self.viewer(1, zoom: 150, zoomedIn: true))
        #expect(small.stateID == "1.3", "zoomed in before the step: zoom out first")
    }
}
