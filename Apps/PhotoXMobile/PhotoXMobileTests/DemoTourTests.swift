import Testing
@testable import PhotoXMobile

/// The tour's steps follow the window's state: done only by a change made
/// after the step began, and a step off its screen points the way back.
@MainActor
struct DemoTourTests {
    typealias O = DemoTour.Observed
    static let grid = O()
    static func viewer(_ photo: Int, zoom: Int = 37) -> O { O(inViewer: true, photo: photo, zoomPercent: zoom) }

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
        #expect(tour.hint == nil && !tour.hasNextChapter)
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
