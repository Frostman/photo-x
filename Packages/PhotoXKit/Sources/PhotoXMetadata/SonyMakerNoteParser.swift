import PhotoXModel

/// The Sony maker note: an IFD inside the EXIF maker-note value, with value
/// offsets relative to the enclosing TIFF block. HIF and JPG start it with
/// the 12-byte header `SONY DSC \0\0\0`; ARW has no header.
///
/// Blocks 0x9400 and 0x9402 are stored with a byte substitution
/// (`SonyCipher`), and their layout changes between bodies. Each is decoded
/// only when it passes a check; otherwise its fields are absent:
/// - 0x9400: first stored byte from a layout measured on real files, and a
///   valid orientation byte.
/// - 0x9402: its copy of the focus mode equals the plain tag 0x201b.
enum SonyMakerNoteParser {
    private enum Tag {
        static let focusMode: UInt16 = 0x201B
        static let afAreaModeSetting: UInt16 = 0x201C
        static let afTracking: UInt16 = 0x2021
        static let focusLocation: UInt16 = 0x2027
        static let focalPlaneAF: UInt16 = 0x202A
        static let focusFrameSize: UInt16 = 0x2037
        static let block9400: UInt16 = 0x9400
        static let block9402: UInt16 = 0x9402
        static let releaseMode: UInt16 = 0xB049
        static let sequenceNumber: UInt16 = 0xB04A
    }

    /// First stored byte of block 0x9400 for the layouts measured so far:
    /// 0x33 (ILCE-1M2), 0x26 (ILCE-6400). Add a body by measuring it.
    static let known9400Layouts: Set<UInt8> = [0x33, 0x26]

    static func parse(_ note: TIFF.Entry, in t: TIFF) -> SonyMakerNote? {
        let header = t.bytes.matches(note.valueOffset, "SONY DSC \0\0\0") ? 12 : 0
        if header == 0, t.bytes.matches(note.valueOffset, "SONY") { return nil }  // a header we haven't measured
        let ifd = t.directory(at: note.valueOffset + header)
        guard !ifd.isEmpty else { return nil }

        var s = SonyMakerNote()
        s.sequenceNumber = t.uint(ifd[Tag.sequenceNumber])
        s.releaseMode = t.uint(ifd[Tag.releaseMode])
        s.focusMode = byte(ifd[Tag.focusMode])
        s.afAreaModeSetting = byte(ifd[Tag.afAreaModeSetting])
        s.afTracking = byte(ifd[Tag.afTracking])

        let location = t.uints(ifd[Tag.focusLocation])
        if location.count >= 4 {
            s.focusLocation = .init(imageSize: PixelSize(width: Int(location[0]), height: Int(location[1])),
                                    point: PixelPoint(x: Int(location[2]), y: Int(location[3])))
        }
        if let raw = ifd[Tag.focusFrameSize]?.bytes, raw.count >= 6 {
            let b = Bytes(Array(raw), littleEndian: t.bytes.littleEndian)
            if let w = b.u16(0), let h = b.u16(2), let flag = b.u16(4) {
                s.focusFrameSize = .init(size: PixelSize(width: Int(w), height: Int(h)), flag: Int(flag))
            }
        }
        if let raw = ifd[Tag.focalPlaneAF]?.bytes {
            s.focalPlaneAF = focalPlaneAF(Bytes(Array(raw), littleEndian: t.bytes.littleEndian))
        }
        if let raw = ifd[Tag.block9400]?.bytes {
            decode9400(Array(raw), littleEndian: t.bytes.littleEndian, into: &s)
        }
        if let raw = ifd[Tag.block9402]?.bytes {
            decode9402(Array(raw), into: &s)
        }
        return s
    }

    private static func byte(_ entry: TIFF.Entry?) -> Int? {
        entry?.bytes?.first.map(Int.init)
    }

    /// Byte 0: layout version (1). Byte 1: points used. Then the grid size
    /// and one (x, y) pair per point, all 16-bit.
    static func focalPlaneAF(_ b: Bytes) -> SonyMakerNote.FocalPlaneAF? {
        guard b.u8(0) == 1, let used = b.u8(1), let gw = b.u16(2), let gh = b.u16(4) else { return nil }
        var points: [PixelPoint] = []
        for i in 0 ..< min(Int(used), 15) {
            guard let x = b.u16(6 + 4 * i), let y = b.u16(8 + 4 * i) else { break }
            points.append(PixelPoint(x: Int(x), y: Int(y)))
        }
        return .init(grid: PixelSize(width: Int(gw), height: Int(gh)), points: points)
    }

    private static func decode9400(_ stored: [UInt8], littleEndian: Bool, into s: inout SonyMakerNote) {
        guard let first = stored.first, known9400Layouts.contains(first), stored.count > 0x29 else { return }
        let d = Bytes(SonyCipher.decipher(stored), littleEndian: littleEndian)
        guard let o = d.u8(0x29), let orientation = Orientation(rawValue: Int(o)),
              [.up, .down, .right, .left].contains(orientation) else { return }
        s.cameraOrientation = orientation
        s.sequenceImageIndex = d.u32(0x12).map(Int.init)
        s.sequenceLength = d.u8(0x16).map(Int.init)
        s.sequenceFileIndex = d.u32(0x1A).map(Int.init)
    }

    private static func decode9402(_ stored: [UInt8], into s: inout SonyMakerNote) {
        guard let focusMode = s.focusMode, stored.count > 0x2D else { return }
        let d = SonyCipher.decipher(stored)
        guard Int(d[0x16] & 0x7F) == focusMode else { return }
        s.afAreaMode = Int(d[0x17])
        s.focusPosition = Int(d[0x2D])
    }
}

/// Sony's byte substitution for its enciphered maker-note blocks: a stored
/// byte is b³ mod 249 for b < 249; 249…255 are stored unchanged. The table
/// is built from that rule. Package-wide: the demo shoot enciphers its
/// maker notes with it.
package enum SonyCipher {
    static let decipherTable: [UInt8] = {
        var table = (0 ... 255).map { UInt8($0) }
        for b in 0 ..< 249 {
            table[(b * b * b) % 249] = UInt8(b)
        }
        return table
    }()

    package static func encipher(_ byte: UInt8) -> UInt8 {
        let b = Int(byte)
        return b < 249 ? UInt8((b * b * b) % 249) : byte
    }

    static func decipher(_ stored: [UInt8]) -> [UInt8] {
        stored.map { decipherTable[Int($0)] }
    }
}
