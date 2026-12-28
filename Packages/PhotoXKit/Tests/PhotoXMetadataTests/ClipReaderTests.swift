import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXMetadata

struct ClipReaderTests {
    static let url = URL(filePath: "/card/CLIP/C0001.MP4")

    func header(_ data: Data, info: Data? = nil, fs: MemoryFileSystem = MemoryFileSystem()) throws -> ClipHeader? {
        fs.add(Self.url.path, data: data)
        let xml = URL(filePath: "/card/CLIP/C0001M01.XML")
        if let info { fs.add(xml.path, data: info) }
        return try ClipReader.header(Self.url, size: Int64(data.count), info: info == nil ? nil : xml, using: fs)
    }

    @Test func readsAClipInThreeSmallReads() throws {
        let fs = MemoryFileSystem()
        var clip = SyntheticClip(material: 7, frames: 600)
        clip.gamma = "s-log3-cine"
        let found = try #require(try header(clip.mp4, fs: fs))
        #expect(abs(found.info.duration - 10.01) < 0.001)
        #expect(found.info.frameRate.map { abs($0 - 59.94) < 0.001 } == true)
        #expect(found.info.slowdown == nil)
        #expect(found.info.pixelSize == PixelSize(width: 3840, height: 2160))
        #expect(found.info.codec == "hvc1" && found.info.chroma == 422 && found.info.bitDepth == 10 && found.info.sound == "twos")
        #expect(found.info.gamma == "s-log3-cine" && found.info.primaries == "rec709")
        #expect(found.metadata.model == "ILCE-0" && found.metadata.lensModel == "Synthetic 50mm F2")
        #expect(found.metadata.captureTime == CaptureTime(year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5, utcOffsetMinutes: -480))
        let e = found.metadata.exposure
        #expect(e.fNumber == 2 && e.exposureTime == Fraction(1, 120) && e.iso == 400 && e.focalLength == 50 && e.focalLength35mm == 50)
        #expect(found.info.focusDistance.map { abs($0 - 2.5) < 0.001 } == true)
        #expect(fs.counts.reads["C0001.MP4"] == 3)
        #expect(fs.counts.bytesRead["C0001.MP4"]! < clip.mp4.count / 8, "never the pictures")
    }

    @Test func theIndexCanComeFirstAndThePictureSizeCanBeLong() throws {
        for (first, long) in [(true, false), (false, true), (true, true)] {
            var clip = SyntheticClip(material: 7, frames: 3000)
            clip.indexFirst = first
            clip.longPictureSize = long
            let found = try #require(try header(clip.mp4))
            #expect(abs(found.info.duration - 50.05) < 0.001 && found.metadata.exposure.iso == 400 && found.info.clipID != nil)
        }
    }

    @Test func slowMotionSaysHowMuch() throws {
        var clip = SyntheticClip(material: 1)
        clip.timescale = 24_000
        clip.formatFps = "23.98p"
        clip.captureFps = "119.88p"
        let slow = try #require(try header(clip.mp4)?.info.slowdown)
        #expect(abs(slow - 5) < 0.01)
    }

    @Test func theSidecarXMLIsUsedOnlyWithoutTheClipsOwn() throws {
        var clip = SyntheticClip(material: 1)
        let other = SyntheticClip(material: 2, created: "2020-01-01T00:00:00+01:00")
        #expect(try header(clip.mp4, info: other.xml)?.metadata.captureTime?.year == 2026)
        clip.describesItself = false
        let found = try #require(try header(clip.mp4, info: other.xml))
        #expect(found.metadata.captureTime?.year == 2020 && found.metadata.captureTime?.utcOffsetMinutes == 60)
        let bare = try #require(try header(clip.mp4))
        #expect(bare.metadata.captureTime == nil && bare.info.clipID == nil && bare.info.duration > 2)
    }

    /// The ID in the file has the camera's in it: only a digest leaves the
    /// reader, the same for a clip and its proxy.
    @Test func theClipIDIsADigestSharedWithTheProxy() throws {
        let clip = SyntheticClip(material: 0xABCDEF)
        var proxy = clip
        proxy.id = "1" + proxy.id.dropFirst()   // its own instance, the same material
        proxy.width = 1920
        proxy.height = 1080
        let fs = MemoryFileSystem()
        let url = URL(filePath: "/card/SUB/C0001S03.MP4")
        fs.add(url.path, data: proxy.mp4)
        let mine = try #require(try header(clip.mp4)?.info.clipID)
        #expect(try ClipReader.clipID(url, size: Int64(proxy.mp4.count), using: fs) == mine)
        #expect(!mine.uppercased().contains("ABCDEF"))
        #expect(try header(SyntheticClip(material: 0xABCDEE).mp4)?.info.clipID != mine)
    }

    @Test func notAnMP4IsNil() throws {
        #expect(try header(Data()) == nil)
        #expect(try header(Data("ftyp".utf8)) == nil)
        #expect(try header(Data(repeating: 0xFF, count: 10_000)) == nil)
        #expect(try header(SyntheticClip.thumbnail()) == nil)
        #expect(throws: FileSystemError.self) {
            try ClipReader.header(URL(filePath: "/card/none.MP4"), size: 1, using: MemoryFileSystem())
        }
    }

    /// The same sequence on every run (SplitMix64).
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Sample places whose numbers overflow say so.
    @Test func placesThatDontAddUp() {
        let huge = Int(UInt32.max)
        let runs = MovieFile.SamplePlaces(size: 512, chunks: [100], runs: [(0, huge), (huge - 1, 1)], count: huge)
        #expect(runs.offset(of: 0) == 100 && runs.offset(of: huge - 1) == 100 + Int64(huge - 1) * 512)
        let wide = MovieFile.SamplePlaces(size: huge, chunks: [100], runs: [(0, huge)], count: huge)
        #expect(wide.offset(of: huge - 1) == nil)
        let far = MovieFile.SamplePlaces(size: 512, chunks: [.max], runs: [(0, 2)], count: 2)
        #expect(far.offset(of: 0) == .max && far.offset(of: 1) == nil)
    }

    /// Boxes in boxes without end, and lengths and rates no camera writes.
    @Test func absurdNumbersArentAClip() throws {
        func box(_ type: String, _ body: Data) -> Data {
            Data(withUnsafeBytes(of: UInt32(body.count + 8).bigEndian, Array.init)) + Data(type.utf8) + body
        }
        // 100,000 boxes, each in the one before.
        let levels = 100_000
        var nested = Data(capacity: levels * 8)
        for i in 0 ..< levels { nested += Data(withUnsafeBytes(of: UInt32((levels - i) * 8).bigEndian, Array.init)) + Data("mdia".utf8) }
        #expect(try header(box("ftyp", Data("XAVC".utf8)) + box("moov", box("trak", nested))) == nil)

        var long = SyntheticClip(material: 1, frames: 100)
        long.timescale = 1
        long.frameLength = 1_000_000
        #expect(try header(long.mp4) == nil, "over three years")

        var fast = SyntheticClip(material: 1, frames: 5000)
        fast.frameLength = 1   // 60,000 a second
        let found = try #require(try header(fast.mp4))
        #expect(found.info.frameRate.map { $0 < 1000 } == true, "the camera's own word for it")
        let fs = MemoryFileSystem()
        #expect(try reader(fast, fs) == nil)
    }

    /// Cut short or damaged anywhere: nil or partial, never a trap.
    @Test func damagedFilesNeverTrap() throws {
        let whole = SyntheticClip(material: 3, frames: 8).mp4
        for length in stride(from: 0, to: whole.count, by: 37) { _ = try header(whole.prefix(length)) }
        var random = Seeded(state: 0x5EED_C11B)
        for _ in 0 ..< 3000 {
            var bytes = whole
            for _ in 0 ..< Int.random(in: 1 ... 12, using: &random) {
                bytes[Int.random(in: 0 ..< bytes.count, using: &random)] = [0, 1, 0x7F, 0x80, 0xFF].randomElement(using: &random)!
            }
            _ = try header(bytes)
            let fs = MemoryFileSystem()
            fs.add(Self.url.path, data: bytes)
            if let focus = try ClipFocusReader(Self.url, using: fs) { _ = try? focus.boxes(0 ..< .max, using: fs) }
        }
    }

    @Test(arguments: [
        ("2026-01-02T03:04:05+05:30", 330), ("2026-01-02T03:04:05-08:00", -480), ("2026-01-02T03:04:05Z", 0), ("2026-01-02T03:04:05", nil),
    ] as [(String, Int?)])
    func times(text: String, offset: Int?) {
        #expect(ClipDescription.time(text) == CaptureTime(year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5, utcOffsetMinutes: offset))
    }

    @Test(arguments: ["", "2026-01-02", "2026-13-02T03:04:05", "2026-01-02T03:04:05*08:00", "2026-01-02T03:04:05-8", "20x6-01-02T03:04:05"])
    func badTimes(text: String) { #expect(ClipDescription.time(text) == nil) }

    @Test func rates() {
        #expect(ClipDescription.rate("59.94p").map { abs($0 - 60_000.0 / 1001) < 1e-9 } == true)
        #expect(ClipDescription.rate("23.98p").map { abs($0 - 24_000.0 / 1001) < 1e-9 } == true)
        #expect(ClipDescription.rate("25.00p") == 25)
        #expect(ClipDescription.rate("p") == nil)
    }

    @Test func distances() {
        #expect(FrameData.metres(0x0002) == 2)
        #expect(FrameData.metres(0xD9C4).map { abs($0 - 2.5) < 1e-9 } == true)
        #expect(FrameData.metres(0x228F) == .infinity || FrameData.metres(0x228F) == 65_500)
        #expect(FrameData.metres(0) == nil)
    }

    @Test func aFramesPlaceFollowsTheChunkRuns() {
        let places = MovieFile.SamplePlaces(size: 10, chunks: [100, 200, 300], runs: [(0, 3), (2, 1)], count: 7)
        #expect((0 ..< 7).map { places.offset(of: $0) } == [100, 110, 120, 200, 210, 220, 300])
        #expect(places.offset(of: 7) == nil && places.offset(of: -1) == nil)
    }

    // MARK: Focus frame

    /// Items for a focus frame at `x`, 48 down, 64 by 96 in 640 by 480.
    static func focus(_ x: Int, size: (Int, Int) = (64, 96), space: (Int, Int) = (640, 480)) -> [(UInt16, [UInt8])] {
        func pair(_ a: Int, _ b: Int) -> [UInt8] { SyntheticClip.u16(a) + SyntheticClip.u16(b) }
        return [(0xE54B, pair(x, 48)), (0xE54C, pair(size.0, size.1)), (0xE572, pair(space.0, space.1))]
    }

    func reader(_ clip: SyntheticClip, _ fs: MemoryFileSystem) throws -> ClipFocusReader? {
        fs.add(Self.url.path, data: clip.mp4)
        return try ClipFocusReader(Self.url, using: fs)
    }

    /// Each picture gets the frame written 8 records later (at 59.94p), the
    /// last ones the last there is.
    @Test func theFocusFrameOfEachPicture() throws {
        var clip = SyntheticClip(material: 7, frames: 200)
        clip.extra = { $0 == 20 ? [] : Self.focus($0) }
        let fs = MemoryFileSystem()
        let focus = try #require(try reader(clip, fs))
        #expect(focus.count == 200 && abs(focus.frameRate - 59.94) < 0.01)
        let boxes = try focus.boxes(0 ..< 60, using: fs)
        #expect(boxes.count == 60)
        #expect(boxes[0] == .init(x: 8.0 / 640, y: 0.1, width: 0.1, height: 0.2))
        #expect(boxes[59]?.x == 67.0 / 640)
        #expect(boxes[12] == nil && boxes[11] != nil && boxes[13] != nil, "a picture without one")
        #expect(try focus.boxes(190 ..< 260, using: fs).map { $0?.x } == (190 ..< 200).map { Double(min($0 + 8, 199)) / 640 })
        #expect(try focus.boxes(300 ..< 310, using: fs).isEmpty)
    }

    /// The delay is a time, so fewer pictures at a lower rate.
    @Test func theDelayAtOtherRates() throws {
        var clip = SyntheticClip(material: 7, frames: 60)
        clip.timescale = 24_000
        clip.extra = { Self.focus($0) }
        let fs = MemoryFileSystem()
        #expect(try reader(clip, fs)?.boxes(0 ..< 1, using: fs) == [.init(x: 3.0 / 640, y: 0.1, width: 0.1, height: 0.2)])
    }

    /// No value, the whole picture, or a frame outside it: none.
    @Test func whatIsntAFocusFrame() throws {
        #expect(FrameData.box((0, 0), (640, 480), in: (640, 480)) == nil, "the whole picture")
        #expect(FrameData.box((0xFFFF, 0xFFFF), (0xFFFF, 0xFFFF), in: (640, 480)) == nil)
        #expect(FrameData.box((0, 0), (10, 10), in: (0xFFFF, 0xFFFF)) == nil)
        #expect(FrameData.box((600, 0), (64, 10), in: (640, 480)) == nil, "past the edge")
        #expect(FrameData.box((0, 0), (0, 10), in: (640, 480)) == nil && FrameData.box(nil, (1, 1), in: (640, 480)) == nil)
        #expect(FrameData.box((576, 0), (64, 480), in: (640, 480)) != nil, "up to the edge, full height")
        let fs = MemoryFileSystem()
        #expect(try reader(SyntheticClip(material: 1), fs)?.boxes(0 ..< 3, using: fs) == [nil, nil, nil], "no such data")
        fs.add(Self.url.path, data: Data(count: 4096))
        #expect(try ClipFocusReader(Self.url, using: fs) == nil, "not a clip")
    }
}
