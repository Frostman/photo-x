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

    /// Cut short or damaged anywhere: nil or partial, never a trap.
    @Test func damagedFilesNeverTrap() throws {
        let whole = SyntheticClip(material: 3, frames: 8).mp4
        for length in stride(from: 0, to: whole.count, by: 37) { _ = try header(whole.prefix(length)) }
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 3000 {
            var bytes = whole
            for _ in 0 ..< Int.random(in: 1 ... 12, using: &random) {
                bytes[Int.random(in: 0 ..< bytes.count, using: &random)] = [0, 1, 0x7F, 0x80, 0xFF].randomElement(using: &random)!
            }
            _ = try header(bytes)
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
}
