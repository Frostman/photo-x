import CoreGraphics
import Testing
@testable import PhotoXMobile

struct GridColumnsTests {
    typealias G = GridColumns

    @Test func eachScreenAndTurnHasItsOwnPlace() {
        // Duo: inner 951×669, outer a phone-sized screen.
        let innerLandscape = G.place(screen: CGSize(width: 951, height: 669), window: CGSize(width: 951, height: 669))
        let innerPortrait = G.place(screen: CGSize(width: 669, height: 951), window: CGSize(width: 669, height: 951))
        let outer = G.place(screen: CGSize(width: 402, height: 874), window: CGSize(width: 402, height: 874))
        #expect(innerLandscape.key == "951x669-landscape")
        #expect(innerPortrait.key == "951x669-portrait")
        #expect(outer.key == "874x402-portrait")
        #expect(Set([innerLandscape.key, innerPortrait.key, outer.key]).count == 3)
        #expect(innerLandscape.title == "951 × 669 pt screen, landscape")
    }

    @Test func aNarrowerWindowAddsItsWidth() {
        let full = G.place(screen: CGSize(width: 1210, height: 834), window: CGSize(width: 1210, height: 834))
        let half = G.place(screen: CGSize(width: 1210, height: 834), window: CGSize(width: 600, height: 834))
        #expect(full.key == "1210x834-landscape")
        #expect(half.key == "1210x834-portrait-w600")
        #expect(half.title.contains("window about 600 pt wide"))
        #expect(full.defaultCount == 8)
        #expect(half.defaultCount == 4)
    }

    /// Even counts on the open Duo (Apple's advice for the fold): 6 and 4;
    /// closed (466 × 678 pt): 4 and 3.
    @Test func theDuosDefaults() {
        #expect(G.defaultCount(width: 951) == 6)
        #expect(G.defaultCount(width: 669) == 4)
        #expect(G.defaultCount(width: 678) == 4)
        #expect(G.defaultCount(width: 466) == 3)
    }

    @Test func pinchingOutMeansFewerColumns() {
        #expect(G.pinched(from: 6, scale: 2) == 3)
        #expect(G.pinched(from: 6, scale: 0.5) == 12)
        #expect(G.pinched(from: 6, scale: 1.1) == 5)
        #expect(G.pinched(from: 6, scale: 1) == 6)
        #expect(G.pinched(from: 3, scale: 4) == G.range.lowerBound)
        #expect(G.pinched(from: 10, scale: 0.2) == G.range.upperBound)
        #expect(G.pinched(from: 6, scale: 0) == 6)
    }
}
