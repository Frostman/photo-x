import Foundation
import PhotoXModel
import Testing
@testable import PhotoXMetadata

struct ExifParserTests {
    private func parse(_ tiff: [UInt8]) throws -> PhotoMetadata {
        try #require(ExifParser.parse(tiff: tiff)).metadata
    }

    @Test(arguments: [true, false])
    func standardExif(littleEndian: Bool) throws {
        let m = try parse(Synthetic.sonyTIFF(littleEndian: littleEndian, orientation: 6))
        #expect(m.make == "SONY")
        #expect(m.model == "ILCE-1M2")
        #expect(m.lensModel == "Test Lens 35mm")
        #expect(m.orientation == .right)
        #expect(m.exposure.exposureTime == Fraction(1, 250))
        #expect(m.exposure.fNumber == 4.0)
        #expect(m.exposure.iso == 200)
        #expect(m.exposure.focalLength == 35)
        #expect(m.exposure.focalLength35mm == 35)
        #expect(m.pixelSize == PixelSize(width: 8640, height: 5760))
        #expect(m.captureTime == CaptureTime(year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5,
                                             subsecondDigits: "123", utcOffsetMinutes: 60))
    }

    /// Extended ISO above 65535 (the A1 II goes to 102400): the SHORT holds
    /// 65535, the real value is in a LONG sensitivity tag.
    @Test func isoAbove65535ComesFromTheSensitivityTags() throws {
        let rei = try parse(Synthetic.sonyTIFF(iso: 65535, extraExif: [(0x8830, .shorts([2])), (0x8832, .longs([102_400]))]))
        #expect(rei.exposure.iso == 102_400)
        let speed = try parse(Synthetic.sonyTIFF(iso: 65535, extraExif: [(0x8830, .shorts([3])), (0x8833, .longs([81_920]))]))
        #expect(speed.exposure.iso == 81_920)
        let neither = try parse(Synthetic.sonyTIFF(iso: 65535))
        #expect(neither.exposure.iso == 65535)
    }

    @Test(arguments: [true, false])
    func sonyPlainTags(littleEndian: Bool) throws {
        let points: [(UInt16, UInt16)] = (0 ..< 15).map { (UInt16(300 + $0), UInt16(200 + $0)) }
        let note = Synthetic.sonyNote(littleEndian: littleEndian, afPoints: points)
        let s = try #require(try parse(Synthetic.sonyTIFF(littleEndian: littleEndian, note: note)).sony)
        #expect(s.sequenceNumber == 3)
        #expect(s.releaseMode == 2)
        #expect(s.focusMode == 3)
        #expect(s.afAreaModeSetting == 0)
        #expect(s.afTracking == 0)
        #expect(s.focusLocation == .init(imageSize: PixelSize(width: 8640, height: 5760), point: PixelPoint(x: 4320, y: 2880)))
        #expect(s.focusFrameSize == .init(size: PixelSize(width: 189, height: 192), flag: 257))
        let af = try #require(s.focalPlaneAF)
        #expect(af.grid == PixelSize(width: 640, height: 428))
        #expect(af.points.count == 15)
        #expect(af.points.last == PixelPoint(x: 314, y: 214))
    }

    @Test func pointsBeyondFifteenOrBeyondTheBlockAreDropped() {
        // A count byte of 20 still yields at most 15 points.
        let fifteen = (0 ..< 15).map { (UInt16($0), UInt16($0)) }
        let a = SonyMakerNoteParser.focalPlaneAF(Bytes(Synthetic.focalPlaneAF(points: fifteen, used: 20)))
        #expect(a?.points.count == 15)
        // A count larger than the bytes hold yields only the points present.
        let short: [UInt8] = [1, 9, 128, 2, 172, 1, 10, 0, 20, 0]
        #expect(SonyMakerNoteParser.focalPlaneAF(Bytes(short))?.points == [PixelPoint(x: 10, y: 20)])
        // Unknown layout version: absent.
        #expect(SonyMakerNoteParser.focalPlaneAF(Bytes([2, 1, 0, 0, 0, 0, 0, 0, 0, 0])) == nil)
    }

    @Test(arguments: [true, false])
    func encipheredBlocks(littleEndian: Bool) throws {
        let s = try #require(try parse(Synthetic.sonyTIFF(littleEndian: littleEndian)).sony)
        #expect(s.cameraOrientation == .left)
        #expect(s.sequenceImageIndex == 2)
        #expect(s.sequenceLength == 0)
        #expect(s.sequenceFileIndex == 1)
        #expect(s.afAreaMode == 21)
        #expect(s.focusPosition == 148)
    }

    @Test func unmeasured9400LayoutIsSkipped() throws {
        var plain = Synthetic.block9400()
        plain[0] = 0x40   // stores as a byte not in known9400Layouts
        #expect(!SonyMakerNoteParser.known9400Layouts.contains(SonyCipher.encipher(0x40)))
        let s = try #require(try parse(Synthetic.sonyTIFF(note: Synthetic.sonyNote(block9400: plain))).sony)
        #expect(s.cameraOrientation == nil)
        #expect(s.sequenceImageIndex == nil)
        #expect(s.afAreaMode == 21, "0x9402 is checked on its own")
    }

    @Test func invalidOrientationSkips9400() throws {
        let note = Synthetic.sonyNote(block9400: Synthetic.block9400(orientation: 2))
        let s = try #require(try parse(Synthetic.sonyTIFF(note: note)).sony)
        #expect(s.cameraOrientation == nil)
        #expect(s.sequenceFileIndex == nil)
    }

    @Test func block9402MustAgreeWithThePlainFocusMode() throws {
        let note = Synthetic.sonyNote(focusMode: 3, block9402: Synthetic.block9402(focusMode: 2))
        let s = try #require(try parse(Synthetic.sonyTIFF(note: note)).sony)
        #expect(s.focusMode == 3)
        #expect(s.afAreaMode == nil)
        #expect(s.focusPosition == nil)
        #expect(s.cameraOrientation == .left, "0x9400 is checked on its own")
    }

    @Test func unknownSonyHeaderIsSkipped() throws {
        let m = try parse(Synthetic.sonyTIFF(header: Array("SONY XYZ ".utf8) + [0, 0, 0]))
        #expect(m.sony == nil)
        #expect(m.make == "SONY")
    }

    @Test func noMakerNoteForOtherMakes() throws {
        #expect(try parse(Synthetic.sonyTIFF(make: "Canon")).sony == nil)
    }

    @Test func cipherRoundTrips() {
        for b in 0 ... 255 {
            let byte = UInt8(b)
            #expect(SonyCipher.decipher([SonyCipher.encipher(byte)]) == [byte])
        }
        #expect(SonyCipher.encipher(0x3F) == 0x33)   // measured on ILCE-1M2 files
    }

    @Test func notATIFF() {
        #expect(ExifParser.parse(tiff: Array("JUNKJUNKJUNK".utf8)) == nil)
        #expect(ExifParser.parse(tiff: []) == nil)
    }

    @Test func captureTimeEdgeCases() {
        #expect(ExifParser.captureTime(date: "2026:13:01 00:00:00", subseconds: nil, offset: nil) == nil)
        #expect(ExifParser.captureTime(date: "    :  :     :  :  ", subseconds: nil, offset: nil) == nil)
        let t = ExifParser.captureTime(date: "2025:01:02 03:04:05", subseconds: "070 ", offset: "+05:30")
        #expect(t?.subsecondDigits == "070")
        #expect(t?.utcOffsetMinutes == 330)
        #expect(ExifParser.utcOffsetMinutes("08:00") == nil)
        #expect(ExifParser.utcOffsetMinutes("-25:00") == nil)
    }

    @Test func pointerLoopsEnd() throws {
        // IFD0's EXIF pointer points back at IFD0.
        let tiff = Synthetic.tiff(.init([(0x010F, .ascii("SONY")), (0x8769, .rawPointer(8))]))
        let m = try parse(tiff)
        #expect(m.make == "SONY")
        #expect(m.captureTime == nil)
    }

    @Test func valuesPastTheEndAreAbsentAndReported() throws {
        let full = Synthetic.sonyTIFF()
        let cut = Array(full.prefix(full.count / 2))
        let result = try #require(ExifParser.parse(tiff: cut))
        #expect(result.bytesNeeded != nil)
        #expect(result.bytesNeeded! > cut.count)
        #expect(result.bytesNeeded! <= full.count)
        #expect(ExifParser.parse(tiff: full)?.bytesNeeded == nil)
    }
}
