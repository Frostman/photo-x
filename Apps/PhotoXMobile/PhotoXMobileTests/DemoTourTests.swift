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

    /// A tour at the start of chapter 2, its photo still at 100% from 1.3.
    static func atChapterTwo() -> DemoTour {
        let tour = DemoTour()
        tour.observe(grid)
        tour.observe(viewer(0))
        tour.observe(viewer(1))
        tour.observe(viewer(1, zoom: 100, zoomedIn: true))
        tour.nextChapter()
        return tour
    }

    @Test func chapterOneFollowsTapSwipeAndZoom() {
        let tour = DemoTour()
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
        #expect(!tour.hasNextChapter)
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
        let tour = DemoTour()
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
        #expect(tour.hint?.text == "Tap AF overlay to hide the boxes" && tour.hint?.target == .afToggle)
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
    }

    @Test func offItsScreenAStepPointsTheWayBackAndStartsAgain() {
        let tour = DemoTour()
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
        let tour = DemoTour()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, zoom: 100))
        tour.observe(Self.viewer(1, zoom: 100))
        #expect(tour.stateID == "1.3", "already at 100%")
        tour.observe(Self.viewer(1, zoom: 100))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 37))
        #expect(tour.stateID == "1.3", "back to fit isn't the step")
        // Zoomed out, the step starts afresh: zooming in again finishes it.
        tour.observe(Self.viewer(1, zoom: 100))
        #expect(tour.stateID == "done:1")
    }

    /// A photo still loading reports no zoom: that's no start, so its
    /// first fit (here at 120%, a huge screen) doesn't finish the step.
    @Test func aPhotoStillLoadingIsNoStart() {
        let tour = DemoTour()
        tour.observe(Self.grid)
        tour.observe(Self.viewer(0, zoom: 0))
        tour.observe(Self.viewer(1, zoom: 0))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 120))
        #expect(tour.stateID == "1.3")
        tour.observe(Self.viewer(1, zoom: 60))
        tour.observe(Self.viewer(1, zoom: 100))
        #expect(tour.stateID == "done:1")
    }
}
