import CoreGraphics
import Testing
@testable import PhotoXMobile

struct DetailsSwipeTests {
    @Test func aPullPastTheTopCloses() {
        #expect(DetailsPanel.closes(offset: -DetailsPanel.closingPull))
        #expect(DetailsPanel.closes(offset: -120))
    }

    @Test func scrollingAndAShortPullDont() {
        #expect(!DetailsPanel.closes(offset: 0))
        #expect(!DetailsPanel.closes(offset: 300), "scrolled down")
        #expect(!DetailsPanel.closes(offset: -20), "a short pull bounces back")
    }
}
