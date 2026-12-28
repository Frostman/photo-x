import Foundation

/// Builds small MP4s laid out as Sony's cameras write them (picture data,
/// then the index, then the camera's XML), with made-up values and no
/// pictures: enough for everything PhotoX reads of a clip but playing it.
public struct SyntheticClip: Sendable {
    public var id: String
    public var created: String
    public var frames: Int
    public var timescale = 60_000, frameLength = 1_001
    public var width = 3840, height = 2160
    public var formatFps = "59.94p", captureFps = "59.94p"
    public var gamma = "rec709"
    /// Tag and value of each frame's record.
    public var record: [(UInt16, [UInt8])]
    /// More of them, for the record of one frame.
    public var extra: @Sendable (Int) -> [(UInt16, [UInt8])] = { _ in [] }
    /// The index before the picture data, as other apps write it.
    public var indexFirst = false
    /// No XML in the MP4 (another app rewrote it).
    public var describesItself = true
    /// `mdat` with a 64-bit size.
    public var longPictureSize = false

    /// `material`: names the recording; the same for a clip and its proxy.
    public init(material: Int, frames: Int = 120, created: String = "2026-01-02T03:04:05-08:00") {
        id = String(repeating: "0", count: 32) + String(format: "%032X", material)
        self.created = created
        self.frames = frames
        record = [
            (0x8000, [0xE0, 0x00]),                                     // f/2.0
            (0x8001, [0xD9, 0xC4]),                                     // 2.5 m
            (0x8004, [0xD0, 0x32]),                                     // 50 mm full frame
            (0x8005, [0xD0, 0x32]),
            (0x8109, [0, 0, 0, 1, 0, 0, 0, 120]),                       // 1/120
            (0x810B, [0x01, 0x90]),                                     // ISO 400
        ]
    }

    /// The clip's `M01.XML`.
    public var xml: Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <NonRealTimeMeta xmlns="urn:schemas-professionalDisc:nonRealTimeMeta:ver.2.20" lastUpdate="\(created)">
        <TargetMaterial umidRef="\(id)"/>
        <Duration value="\(frames)"/>
        <CreationDate value="\(created)"/>
        <VideoFormat><VideoFrame videoCodec="SYNTHETIC" captureFps="\(captureFps)" formatFps="\(formatFps)"/></VideoFormat>
        <Device manufacturer="Sony" modelName="ILCE-0" serialNo="0"/>
        <Lens modelName="Synthetic 50mm F2"/>
        <AcquisitionRecord><Group name="CameraUnitMetadataSet"><Item name="CaptureGammaEquation" value="\(gamma)"/><Item name="CaptureColorPrimaries" value="rec709"/></Group></AcquisitionRecord>
        </NonRealTimeMeta>
        """.utf8)
    }

    /// One frame's record, padded to `recordLength`.
    static let recordLength = 512
    func recordBytes(_ frame: Int) -> [UInt8] {
        var items: [UInt8] = []
        for (tag, value) in record + extra(frame) { items += Self.u16(Int(tag)) + Self.u16(value.count) + value }
        var out: [UInt8] = [0, 28] + [UInt8](repeating: 0, count: 26)
        out += [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x53, 0x01, 0x01, 0x0C, 0x02, 0x01, 0x01, 0x02, 0x01, 0x00, 0x00]
        out += [0x83, 0, UInt8(items.count >> 8), UInt8(items.count & 0xFF)] + items
        return out + [UInt8](repeating: 0, count: Self.recordLength - out.count)
    }

    public var mp4: Data {
        let ftyp = Self.box("ftyp", Array("XAVC".utf8) + [1, 0x0B, 0x1F, 0xFF] + Array("XAVCmp42".utf8))
        // Two frames to a chunk, each frame's record then a stand-in for its picture.
        let perChunk = 2, chunkCount = (frames + perChunk - 1) / perChunk, filler = 64
        var pictures: [UInt8] = [], offsets: [Int] = []
        for chunk in 0 ..< chunkCount {
            offsets.append(pictures.count)
            for i in 0 ..< min(perChunk, frames - chunk * perChunk) { pictures += recordBytes(chunk * perChunk + i) }
            pictures += [UInt8](repeating: 0xAA, count: filler)
        }
        let mdat = longPictureSize
            ? Self.u32(1) + Array("mdat".utf8) + Self.u32(0) + Self.u32(pictures.count + 16) + pictures
            : Self.box("mdat", pictures)
        let header = longPictureSize ? 16 : 8
        let index = { (start: Int) in moov(chunks: offsets.map { $0 + start + header }, perChunk: perChunk) }
        let meta = describesItself ? Self.box("meta", [0, 0, 0, 0] + Self.box("hdlr", [UInt8](repeating: 0, count: 24)) + [UInt8](xml)) : []
        let bytes = indexFirst
            ? ftyp + index(ftyp.count + index(0).count) + mdat + meta
            : ftyp + mdat + index(ftyp.count) + meta
        return Data(bytes)
    }

    private func moov(chunks: [Int], perChunk: Int) -> [UInt8] {
        let duration = frames * frameLength
        let mvhd = Self.box("mvhd", Self.u32(0) + Self.u32(0) + Self.u32(0) + Self.u32(timescale) + Self.u32(duration) + [UInt8](repeating: 0, count: 80))
        let hvcC = Self.box("hvcC", [1, 4] + [UInt8](repeating: 0, count: 14) + [0xFC | 2, 0xF8 | 2] + [UInt8](repeating: 0, count: 5))
        let picture = Self.box("hvc1", [UInt8](repeating: 0, count: 24) + Self.u16(width) + Self.u16(height) + [UInt8](repeating: 0, count: 50) + hvcC)
        let sound = Self.box("twos", [UInt8](repeating: 0, count: 28))
        let data = Self.box("rtmd", [UInt8](repeating: 0, count: 8))
        return Self.box("moov", mvhd
            + trak("vide", timescale, duration, picture, sampleSize: 0, count: frames, chunks: chunks, perChunk: perChunk)
            + trak("soun", 48_000, duration * 48_000 / timescale, sound, sampleSize: 4, count: 48_000, chunks: chunks, perChunk: perChunk)
            + trak("meta", timescale, duration, data, sampleSize: Self.recordLength, count: frames, chunks: chunks, perChunk: perChunk))
    }

    private func trak(_ handler: String, _ timescale: Int, _ duration: Int, _ entry: [UInt8], sampleSize: Int, count: Int,
                      chunks: [Int], perChunk: Int) -> [UInt8] {
        let stsd = Self.box("stsd", Self.u32(0) + Self.u32(1) + entry)
        let stsz = Self.box("stsz", Self.u32(0) + Self.u32(sampleSize) + Self.u32(count)
            + (sampleSize == 0 ? [UInt8](repeating: 0, count: count * 4) : []))
        let stsc = Self.box("stsc", Self.u32(0) + Self.u32(1) + Self.u32(1) + Self.u32(perChunk) + Self.u32(1))
        let stco = Self.box("stco", Self.u32(0) + Self.u32(chunks.count) + chunks.flatMap(Self.u32))
        let mdhd = Self.box("mdhd", Self.u32(0) + Self.u32(0) + Self.u32(0) + Self.u32(timescale) + Self.u32(duration) + Self.u32(0))
        let hdlr = Self.box("hdlr", Self.u32(0) + Self.u32(0) + Array(handler.utf8) + [UInt8](repeating: 0, count: 13))
        return Self.box("trak", Self.box("mdia", mdhd + hdlr + Self.box("minf", Self.box("stbl", stsd + stsz + stsc + stco))))
    }

    static func box(_ type: String, _ body: [UInt8]) -> [UInt8] { u32(body.count + 8) + Array(type.utf8) + body }
    public static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// A camera thumbnail (`T01.JPG`): EXIF with its time and a small
    /// embedded JPEG, no real picture. `created`: as the clip's.
    public static func thumbnail(created: String = "2026-01-02T03:04:05-08:00", jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xD9]) -> Data {
        let time = Array((created.prefix(10).replacing("-", with: ":") + " " + created.dropFirst(11).prefix(8)).utf8) + [0]
        let offset = Array(created.dropFirst(19).utf8) + [0]
        // Little-endian TIFF: IFD0 (the EXIF pointer), EXIF IFD, IFD1 (the thumbnail).
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0 ..< n).map { UInt8(v >> (8 * $0) & 0xFF) } }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) -> [UInt8] { le(tag, 2) + le(type, 2) + le(count, 4) + le(value, 4) }
        let exif = 8 + 2 + 12 + 4, times = exif + 2 + 24 + 4, small = times + time.count + offset.count, picture = small + 2 + 36 + 4
        var tiff: [UInt8] = [0x49, 0x49, 42, 0] + le(8, 4)
        tiff += le(1, 2) + entry(0x8769, 4, 1, exif) + le(small, 4)
        tiff += le(2, 2) + entry(0x9003, 2, time.count, times) + entry(0x9011, 2, offset.count, times + time.count) + le(0, 4)
        tiff += time + offset
        tiff += le(3, 2) + entry(0x0103, 3, 1, 6) + entry(0x0201, 4, 1, picture) + entry(0x0202, 4, 1, jpeg.count) + le(0, 4)
        tiff += jpeg
        let body = Array("Exif".utf8) + [0, 0] + tiff
        return Data([0xFF, 0xD8, 0xFF, 0xE1] + u16(body.count + 2) + body + [0xFF, 0xD9])
    }
}
