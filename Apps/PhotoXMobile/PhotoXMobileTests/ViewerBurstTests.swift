import Testing
import PhotoXIndexing
@testable import PhotoXMobile

/// The viewer's burst position and ⌘← / ⌘→, with and without a filter.
struct ViewerBurstTests {
    typealias F = BurstDetector.Frame
    // 0 single · 1–4 burst A (4) · 5 single · 6–8 burst B (3) · 9 single
    static let bursts = Bursts(frames: [
        F(time: 0, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
        F(time: 10, fileIndex: 0, sequenceNumber: 1, releaseMode: 2), F(time: 10.2, fileIndex: 1, sequenceNumber: 2, releaseMode: 2),
        F(time: 10.4, fileIndex: 2, sequenceNumber: 3, releaseMode: 2), F(time: 10.6, fileIndex: 3, sequenceNumber: 4, releaseMode: 2),
        F(time: 20, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
        F(time: 30, fileIndex: 0, sequenceNumber: 1, releaseMode: 2), F(time: 30.2, fileIndex: 1, sequenceNumber: 2, releaseMode: 2),
        F(time: 30.4, fileIndex: 2, sequenceNumber: 3, releaseMode: 2),
        F(time: 40, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
    ])
    static let all = Array(0 ..< 10)

    @Test func thePillCountsTheBurstsFrames() {
        #expect(Self.bursts.ranges == [1 ..< 5, 6 ..< 9])
        #expect(ViewerModel.burstPlace(of: 3, shown: Self.all, bursts: Self.bursts)! == (3, 4))
        #expect(ViewerModel.burstPlace(of: 0, shown: Self.all, bursts: Self.bursts) == nil)
        // A filter hiding frames 2 and 4: frame 3 is the 2nd of 2 shown.
        let shown = [0, 1, 3, 5, 6, 7, 8, 9]
        #expect(ViewerModel.burstPlace(of: 3, shown: shown, bursts: Self.bursts)! == (2, 2))
        // On a frame the filter no longer shows (it stays on screen).
        #expect(ViewerModel.burstPlace(of: 2, shown: shown, bursts: Self.bursts)! == (1, 2))
    }

    @Test func commandArrowsJumpToTheNextOrPreviousBurstsFirstFrame() {
        let target = { (from: Int, forward: Bool, shown: [Int]) in
            ViewerModel.burstTarget(from: from, forward: forward, shown: shown, bursts: Self.bursts)
        }
        #expect(target(0, true, Self.all) == 1)
        #expect(target(2, true, Self.all) == 6, "from inside a burst, the next one")
        #expect(target(5, true, Self.all) == 6)
        #expect(target(7, true, Self.all) == nil, "no burst after the last")
        #expect(target(7, false, Self.all) == 1, "back: the previous burst's first frame, not this one's")
        #expect(target(5, false, Self.all) == 1)
        #expect(target(2, false, Self.all) == nil)
        // A filter hiding burst B's first frame: its first shown frame.
        #expect(target(3, true, [0, 1, 2, 3, 4, 5, 7, 8, 9]) == 7)
        // A burst with no shown frame is skipped.
        #expect(target(0, true, [0, 5, 6, 7, 8, 9]) == 6)
    }
}
