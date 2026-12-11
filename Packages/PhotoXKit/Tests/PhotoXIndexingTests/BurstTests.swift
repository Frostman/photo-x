import Foundation
import PhotoXFiles
import Testing
@testable import PhotoXIndexing

struct BurstTests {
    typealias Frame = BurstDetector.Frame

    /// A continuous frame at `t` seconds with frame index `i` (nil: no
    /// 0x9400 block) and sequence number `seq`.
    func f(_ t: Double, _ i: Int?, seq: Int? = nil, mode: Int? = 2) -> Frame {
        Frame(time: t, fileIndex: i, sequenceNumber: seq, releaseMode: mode)
    }

    func single(_ t: Double) -> Frame { Frame(time: t, fileIndex: 0, sequenceNumber: 0, releaseMode: 0) }

    @Test func framesNumberedFromZeroMakeABurstAndZeroStartsTheNext() {
        // 0.2 s apart inside, the next burst only 0.384 s later (as in sample/).
        let frames = [f(0, 0), f(0.2, 1), f(0.4, 2), f(0.784, 0), f(0.984, 1), single(5)]
        #expect(BurstDetector.bursts(frames) == [0 ..< 3, 3 ..< 5])
    }

    @Test func aFrameDeletedInTheCameraDoesntSplitABurst() {
        #expect(BurstDetector.bursts([f(0, 0), f(0.2, 1), f(0.6, 3)]) == [0 ..< 3])
    }

    @Test func aFolderStartingMidBurstStillGroupsThoseFrames() {
        #expect(BurstDetector.bursts([f(0, 3), f(0.2, 4), f(0.4, 5), single(3)]) == [0 ..< 3])
    }

    @Test func singleShotsAndLoneFramesArentBursts() {
        #expect(BurstDetector.bursts([single(0), single(0.3), single(0.6)]).isEmpty)
        #expect(BurstDetector.bursts([single(0), f(1, 0), single(1.2)]).isEmpty, "one frame isn't a burst")
    }

    @Test func aLongGapOrTimeGoingBackSplits() {
        #expect(BurstDetector.bursts([f(0, 0), f(1.5, 1)]).isEmpty)
        #expect(BurstDetector.bursts([f(5, 0), f(4.8, 1)]).isEmpty)
        #expect(BurstDetector.bursts([f(0, 0), f(1.0, 1)]) == [0 ..< 2], "1 s is still one burst")
    }

    @Test func withoutTheFrameIndexTheSequenceNumberDecides() {
        #expect(BurstDetector.bursts([f(0, nil, seq: 4), f(0.2, nil, seq: 5), f(0.4, nil, seq: 6)]) == [0 ..< 3])
        #expect(BurstDetector.bursts([f(0, nil, seq: 4), f(0.2, nil, seq: 6)]).isEmpty)
        #expect(BurstDetector.bursts([f(0, nil, seq: 1, mode: nil), f(0.2, nil, seq: 2, mode: nil)]) == [0 ..< 2],
                "no drive mode: a running sequence number counts")
    }

    @Test func bracketsAndOtherDriveModesStaySingleForNow() {
        // ReleaseMode 5 is an exposure bracket (ExifTool; unverified on the A1 II).
        #expect(BurstDetector.bursts([f(0, 0, mode: 5), f(0.2, 1, mode: 5), f(0.4, 2, mode: 5)]).isEmpty)
        #expect(BurstDetector.bursts([f(0, nil, seq: nil, mode: nil), f(0.2, nil, seq: nil, mode: nil)]).isEmpty)
    }

    @Test func burstsLookUpByPosition() {
        let bursts = Bursts(frames: [single(0), f(1, 0), f(1.2, 1), f(1.4, 2), single(3), f(4, 0), f(4.2, 1)])
        #expect(bursts.ranges == [1 ..< 4, 5 ..< 7])
        #expect(bursts.burst(at: 0) == nil && bursts.burst(at: 2) == 0 && bursts.burst(at: 6) == 1)
        #expect(bursts.range(at: 3) == 1 ..< 4 && bursts.range(at: 4) == nil && bursts.burst(at: 99) == nil)
    }

    /// sample/: 13 bursts of 2–5 frames and 5 single shots
    /// (`.frn/research/bursts/findings.md`), each burst numbered 0, 1, 2…
    @Test(.enabled(if: FileManager.default.fileExists(atPath: IndexerSampleTests.sample.path), "needs the local sample/ shoot"))
    func findsTheSampleShootsBursts() async throws {
        let index = try await Indexer.index(IndexerSampleTests.sample, using: LocalFileSystem())
        let bursts = Bursts(index.photos)
        #expect(bursts.ranges.count == 13)
        for range in bursts.ranges {
            let indices = range.map { index.photos[$0].metadata?.sony?.sequenceFileIndex }
            #expect(indices == Array(0 ..< range.count).map(Optional.some), "\(range.map { index.photos[$0].photo.stem })")
            #expect((2 ... 5).contains(range.count))
        }
    }
}
