import Foundation

/// A metadata value as the native parser produces it: raw numbers, or
/// space-joined number lists (`"8640 5760 4320 2880"`), matching
/// exiftool's `-n` output so the two can be compared directly.
enum MetaValue: Equatable, Sendable {
    case int(Int)
    case double(Double)
    case string(String)

    /// Compares with a value decoded from the golden JSON (NSNumber or
    /// String). Doubles get a small relative tolerance.
    func matches(golden: Any) -> Bool {
        switch (self, golden) {
        case (.string(let s), let g as String):
            return s == g
        case (.int(let i), let g as NSNumber):
            let d = g.doubleValue
            return d == d.rounded() && Int(d) == i
        case (.double(let v), let g as NSNumber):
            let o = g.doubleValue
            return abs(o - v) <= 0.0005 * max(1, abs(o))
        default:
            return false
        }
    }
}

/// Native reader for the Sony maker-note tags PhotoX gets from exiftool
/// today (bursts, AF points, focus). Throwaway probe port of the research
/// proof parser; reads only bytes already in memory.
///
/// Input is a TIFF block whose header ("II*\0" / "MM\0*") is at index 0:
/// the Exif item of a HIF, the APP1 payload of a JPG (both returned by the
/// shared thumbnail extractors), or the first bytes of an ARW.
enum SonyMakerNote {
    static func parse(tiff: Data) -> [String: MetaValue]? {
        guard let t = TIFF(tiff) else { return nil }
        var r: [String: MetaValue] = [:]
        guard let ifd0Off = t.u32(4) else { return nil }
        let ifd0 = t.ifd(at: Int(ifd0Off))
        if let o = ifd0[0x0112].flatMap({ t.u16s($0).first }) { r["IFD0:Orientation"] = .int(Int(o)) }
        guard let exifPtr = ifd0[0x8769].flatMap({ t.u32s($0).first }) else { return r }
        let exif = t.ifd(at: Int(exifPtr))
        let fl35 = exif[0xA405].flatMap { t.u16s($0).first }.map(Int.init)
        if let fl35 { r["ExifIFD:FocalLengthIn35mmFormat"] = .int(fl35) }

        // Maker note: offsets inside it are TIFF-relative, like the rest.
        guard let mnEntry = exif[0x927C], let mnOff = mnEntry.valueOffset,
              let mnRaw = mnEntry.bytes else { return r }
        let header = mnRaw.prefix(12)
        let hdr = (header.elementsEqual(Array("SONY DSC \0\0\0".utf8))
                   || header.elementsEqual(Array("SONY CAM \0\0\0".utf8))) ? 12 : 0
        let m = t.ifd(at: mnOff + hdr)

        func u8(_ tag: UInt16) -> Int? { m[tag]?.bytes?.first.map(Int.init) }
        func u16s(_ tag: UInt16) -> [UInt16]? { m[tag].flatMap { t.u16s($0) } }
        func joined(_ v: [UInt16]) -> MetaValue { .string(v.map(String.init).joined(separator: " ")) }

        if let v = u16s(0xB04A)?.first, v != 0xFFFF { r["Sony:SequenceNumber"] = .int(Int(v)) }
        if let v = u16s(0xB049)?.first { r["Sony:ReleaseMode"] = .int(Int(v)) }
        if let v = u16s(0x2027), !v.isEmpty { r["Sony:FocusLocation"] = joined(v) }
        if let v = u16s(0x2037), !v.isEmpty { r["Sony:FocusFrameSize"] = joined(Array(v.prefix(3))) }
        for (tag, name) in [(UInt16(0x201B), "FocusMode"), (0x201C, "AFAreaModeSetting"), (0x2021, "AFTracking")] {
            if let v = u8(tag) { r["Sony:\(name)"] = .int(v) }
        }

        // Focal-plane AF points: version byte 1, count, area, then x/y pairs.
        if let b = m[0x202A]?.bytes, b.count >= 2, b[b.startIndex] == 1 {
            let n = Int(b[b.startIndex + 1])
            r["Sony:FocalPlaneAFPointsUsed"] = .int(n)
            func pair(_ at: Int) -> MetaValue? {
                guard let x = t.u16(in: b, at: at), let y = t.u16(in: b, at: at + 2) else { return nil }
                return .string("\(x) \(y)")
            }
            if n >= 1, let a = pair(2) { r["Sony:FocalPlaneAFPointArea"] = a }
            if n >= 1 {
                for i in 1 ... min(n, 15) {
                    if let p = pair(6 + 4 * (i - 1)) { r["Sony:FocalPlaneAFPointLocation\(i)"] = p }
                }
            }
        }

        // Enciphered blocks.
        if let raw = m[0x9400]?.bytes, let first = raw.first,
           [0x23, 0x24, 0x26, 0x28, 0x31, 0x32, 0x33, 0x41, 0x43].contains(first) {
            let d = Cipher.decipher(raw)
            if d.count > 0x29 {
                r["Sony:CameraOrientation"] = .int(Int(d[0x29]))
                r["Sony:SequenceImageNumber"] = .int(Int(le32(d, 0x12)) + 1)
                r["Sony:SequenceLength"] = .int(Int(d[0x16]))
                r["Sony:SequenceFileNumber"] = .int(Int(le32(d, 0x1A)) + 1)
            }
        }
        if let raw = m[0x9402]?.bytes, let first = raw.first, first != 0x05, first != 0xFF {
            let d = Cipher.decipher(raw)
            if d.count > 0x2D {
                r["Sony:AFAreaMode"] = .int(Int(d[0x17]))
                let fp2 = Int(d[0x2D])
                r["Sony:FocusPosition2"] = .int(fp2)
                if fp2 != 0, let fl35, fl35 != 0 {
                    r["Composite:FocusDistance2"] = fp2 >= 255
                        ? .string("inf")
                        : .double((pow(2, Double(fp2) / 16 - 5) + 1) * Double(fl35) / 1000)
                }
            }
        }
        return r
    }

    private static func le32(_ d: [UInt8], _ at: Int) -> UInt32 {
        UInt32(d[at]) | UInt32(d[at + 1]) << 8 | UInt32(d[at + 2]) << 16 | UInt32(d[at + 3]) << 24
    }

    /// Sony's byte substitution: enciphered c = b³ mod 249 for b < 249;
    /// bytes 249…255 pass through. Decipher with the inverse table.
    enum Cipher {
        static let table: [UInt8] = {
            var dec = (0 ... 255).map { UInt8($0) }
            for b in 0 ..< 249 {
                dec[(b * b * b) % 249] = UInt8(b)
            }
            return dec
        }()

        static func decipher(_ data: Data) -> [UInt8] {
            data.map { table[Int($0)] }
        }
    }
}

/// Minimal TIFF/IFD walker over an in-memory block (header at index 0).
struct TIFF {
    struct Entry {
        let type: UInt16
        let count: Int
        /// TIFF-relative offset of the value bytes (nil when stored inline).
        let valueOffset: Int?
        /// Value bytes, or nil when they fall outside the block.
        let bytes: Data?
    }

    let data: Data
    let little: Bool

    init?(_ data: Data) {
        let d = Data(data) // re-base indices at 0
        guard d.count >= 8 else { return nil }
        if d[0] == 0x49, d[1] == 0x49, d[2] == 42, d[3] == 0 { little = true }
        else if d[0] == 0x4D, d[1] == 0x4D, d[2] == 0, d[3] == 42 { little = false }
        else { return nil }
        self.data = d
    }

    private static let typeSize: [UInt16: Int] = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4]

    func u16(_ at: Int) -> UInt16? { u16(in: data, at: at) }
    func u32(_ at: Int) -> UInt32? {
        guard at >= 0, at + 4 <= data.count else { return nil }
        let b = [data[at], data[at + 1], data[at + 2], data[at + 3]].map(UInt32.init)
        return little ? b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24
                      : b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]
    }

    func u16(in d: Data, at rel: Int) -> UInt16? {
        let at = d.startIndex + rel
        guard rel >= 0, at + 2 <= d.endIndex else { return nil }
        return little ? UInt16(d[at]) | UInt16(d[at + 1]) << 8
                      : UInt16(d[at]) << 8 | UInt16(d[at + 1])
    }

    func u16s(_ e: Entry) -> [UInt16] {
        guard let b = e.bytes else { return [] }
        return (0 ..< b.count / 2).compactMap { u16(in: b, at: $0 * 2) }
    }

    func u32s(_ e: Entry) -> [UInt32] {
        guard let b = e.bytes else { return [] }
        return (0 ..< b.count / 4).compactMap { i in
            let at = b.startIndex + i * 4
            let v = [b[at], b[at + 1], b[at + 2], b[at + 3]].map(UInt32.init)
            return little ? v[0] | v[1] << 8 | v[2] << 16 | v[3] << 24
                          : v[0] << 24 | v[1] << 16 | v[2] << 8 | v[3]
        }
    }

    func ifd(at off: Int) -> [UInt16: Entry] {
        guard let n = u16(off) else { return [:] }
        var out: [UInt16: Entry] = [:]
        for i in 0 ..< Int(n) {
            let e = off + 2 + 12 * i
            guard let tag = u16(e), let type = u16(e + 2), let count = u32(e + 4) else { break }
            let size = (Self.typeSize[type] ?? 0) * Int(count)
            let valueOffset: Int? = size <= 4 ? nil : u32(e + 8).map(Int.init)
            let start = valueOffset ?? (e + 8)
            let bytes: Data? = (start >= 0 && start + size <= data.count)
                ? data.subdata(in: start ..< start + size) : nil
            out[tag] = Entry(type: type, count: Int(count), valueOffset: valueOffset, bytes: bytes)
        }
        return out
    }
}
