import PhotoXModel

/// Standard EXIF from a TIFF block, plus the Sony maker note when the
/// camera is a Sony.
enum ExifParser {
    struct Result {
        var metadata: PhotoMetadata
        /// Set when values lay past the bytes given (see `TIFF`).
        var bytesNeeded: Int?
        /// JPEGs embedded in the IFD chain (IFD0, IFD1, …), as byte ranges
        /// relative to the TIFF block: Sony puts the 160×120 thumbnail in
        /// IFD1 and, in ARW, a 1616×1080 one in IFD0 and a full-size one in IFD2.
        var embeddedJPEGs: [Range<Int>] = []
    }

    /// How many IFDs of the chain are searched for embedded JPEGs.
    private static let maxChainedIFDs = 4

    private enum Tag {
        static let make: UInt16 = 0x010F
        static let model: UInt16 = 0x0110
        static let orientation: UInt16 = 0x0112
        static let exifIFD: UInt16 = 0x8769
        static let exposureTime: UInt16 = 0x829A
        static let fNumber: UInt16 = 0x829D
        static let iso: UInt16 = 0x8827
        static let recommendedExposureIndex: UInt16 = 0x8832
        static let isoSpeed: UInt16 = 0x8833
        static let dateTimeOriginal: UInt16 = 0x9003
        static let offsetTimeOriginal: UInt16 = 0x9011
        static let subSecTimeOriginal: UInt16 = 0x9291
        static let focalLength: UInt16 = 0x920A
        static let makerNote: UInt16 = 0x927C
        static let pixelXDimension: UInt16 = 0xA002
        static let pixelYDimension: UInt16 = 0xA003
        static let focalLength35mm: UInt16 = 0xA405
        static let lensModel: UInt16 = 0xA434
    }

    /// nil when `tiff` doesn't start with a TIFF header.
    static func parse(tiff: [UInt8]) -> Result? {
        guard let t = TIFF(tiff) else { return nil }
        var m = PhotoMetadata()
        guard let first = t.firstIFDOffset else { return Result(metadata: m, bytesNeeded: 8) }
        let ifd0 = t.directory(at: first)
        m.make = t.string(ifd0[Tag.make])
        m.model = t.string(ifd0[Tag.model])
        m.orientation = t.uint(ifd0[Tag.orientation]).flatMap(Orientation.init(rawValue:))

        if let exifOffset = t.uint(ifd0[Tag.exifIFD]) {
            let exif = t.directory(at: exifOffset)
            m.lensModel = t.string(exif[Tag.lensModel])
            m.captureTime = captureTime(date: t.string(exif[Tag.dateTimeOriginal]),
                                        subseconds: t.string(exif[Tag.subSecTimeOriginal]),
                                        offset: t.string(exif[Tag.offsetTimeOriginal]))
            if let (n, d) = t.fractions(exif[Tag.exposureTime]).first { m.exposure.exposureTime = Fraction(n, d) }
            m.exposure.fNumber = decimal(t.fractions(exif[Tag.fNumber]).first)
            // ISO 65535 and up doesn't fit the SHORT: EXIF 2.3 writes 65535
            // there and the real value in one of the LONG sensitivity tags.
            let iso = t.uint(exif[Tag.iso])
            m.exposure.iso = iso == 65535
                ? t.uint(exif[Tag.recommendedExposureIndex]) ?? t.uint(exif[Tag.isoSpeed]) ?? iso
                : iso
            m.exposure.focalLength = decimal(t.fractions(exif[Tag.focalLength]).first)
            m.exposure.focalLength35mm = t.uint(exif[Tag.focalLength35mm])
            if let w = t.uint(exif[Tag.pixelXDimension]), let h = t.uint(exif[Tag.pixelYDimension]) {
                m.pixelSize = PixelSize(width: w, height: h)
            }
            if m.make?.uppercased().hasPrefix("SONY") == true, let note = exif[Tag.makerNote] {
                m.sony = SonyMakerNoteParser.parse(note, in: t)
            }
        }
        var result = Result(metadata: m, bytesNeeded: t.bytesNeeded)
        result.embeddedJPEGs = embeddedJPEGs(t, first: first)
        return result
    }

    /// JPEGInterchangeFormat (0x0201) and its length (0x0202) in each IFD
    /// of the chain. Only the chain's own IFDs: the next-IFD pointer of each.
    private static func embeddedJPEGs(_ t: TIFF, first: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var offset = first
        for _ in 0 ..< maxChainedIFDs {
            let ifd = t.directory(at: offset)
            if let start = t.uint(ifd[0x0201]), let length = t.uint(ifd[0x0202]), length > 0, start <= Int.max / 2 {
                out.append(start ..< start + length)
            }
            guard let n = t.bytes.u16(offset), let next = t.bytes.u32(offset + 2 + 12 * Int(n)), next != 0 else { break }
            offset = Int(next)
        }
        return out
    }

    private static func decimal(_ fraction: (UInt32, UInt32)?) -> Double? {
        guard let (n, d) = fraction, d != 0 else { return nil }
        return Double(n) / Double(d)
    }

    /// "YYYY:MM:DD HH:MM:SS", sub-second digits, "±HH:MM".
    static func captureTime(date: String?, subseconds: String?, offset: String?) -> CaptureTime? {
        guard let date else { return nil }
        let parts = date.split(whereSeparator: { $0 == ":" || $0 == " " }).map { Int($0) }
        guard parts.count == 6, let year = parts[0], let month = parts[1], let day = parts[2],
              let hour = parts[3], let minute = parts[4], let second = parts[5],
              (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...60).contains(second) else { return nil }
        let digits = subseconds.map { String($0.prefix { $0.isASCII && $0.isNumber }) }
        return CaptureTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second,
                           subsecondDigits: digits?.isEmpty == false ? digits : nil,
                           utcOffsetMinutes: offset.flatMap(utcOffsetMinutes))
    }

    static func utcOffsetMinutes(_ text: String) -> Int? {
        let chars = Array(text)
        guard chars.count == 6, chars[0] == "+" || chars[0] == "-", chars[3] == ":",
              let h = Int(String(chars[1...2])), let m = Int(String(chars[4...5])),
              h <= 14, m < 60 else { return nil }
        return (chars[0] == "-" ? -1 : 1) * (h * 60 + m)
    }
}
