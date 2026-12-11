import Foundation
@testable import PhotoXMetadata

/// Builds TIFF blocks, Sony maker notes and HEIF/JPEG wrappers in memory,
/// so the always-run tests never depend on real camera files (which carry
/// body and lens serial numbers).
enum Synthetic {
    indirect enum Value {
        case ascii(String)
        case bytes([UInt8])          // type 1 (BYTE)
        case undefined([UInt8])      // type 7
        case shorts([UInt16])
        case longs([UInt32])
        case rationals([(UInt32, UInt32)])
        case directory(Directory)    // LONG pointer to a sub-IFD
        case makerNote(header: [UInt8], Directory)
        /// A LONG holding a raw offset (for pointer-loop tests).
        case rawPointer(UInt32)
    }

    struct Directory {
        var entries: [(UInt16, Value)]
        init(_ entries: [(UInt16, Value)]) { self.entries = entries }
    }

    /// A TIFF block with `ifd0` as its first IFD.
    static func tiff(_ ifd0: Directory, littleEndian: Bool = true) -> [UInt8] {
        var w = Writer(littleEndian: littleEndian)
        w.buffer = littleEndian ? Array("II".utf8) + [42, 0] : Array("MM".utf8) + [0, 42]
        w.buffer += [0, 0, 0, 0]
        let first = w.write(ifd0)
        w.patch32(4, UInt32(first))
        return w.buffer
    }

    struct Writer {
        let littleEndian: Bool
        var buffer: [UInt8] = []

        func u16(_ v: UInt16) -> [UInt8] {
            littleEndian ? [UInt8(v & 0xFF), UInt8(v >> 8)] : [UInt8(v >> 8), UInt8(v & 0xFF)]
        }

        func u32(_ v: UInt32) -> [UInt8] {
            let b = [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)]
            return littleEndian ? b : b.reversed()
        }

        mutating func patch32(_ at: Int, _ v: UInt32) {
            buffer.replaceSubrange(at ..< at + 4, with: u32(v))
        }

        mutating func align() { if buffer.count % 2 == 1 { buffer.append(0) } }

        /// Writes `dir` at the end of the buffer; returns its offset.
        mutating func write(_ dir: Directory) -> Int {
            align()
            let start = buffer.count
            buffer += u16(UInt16(dir.entries.count))
            buffer += [UInt8](repeating: 0, count: 12 * dir.entries.count + 4)
            for (i, (tag, value)) in dir.entries.enumerated() {
                let e = start + 2 + 12 * i
                let (type, count, payload): (UInt16, Int, [UInt8])
                switch value {
                case .ascii(let s):
                    let b = Array(s.utf8) + [0]
                    (type, count, payload) = (2, b.count, b)
                case .bytes(let b):
                    (type, count, payload) = (1, b.count, b)
                case .undefined(let b):
                    (type, count, payload) = (7, b.count, b)
                case .shorts(let v):
                    (type, count, payload) = (3, v.count, v.flatMap(u16))
                case .longs(let v):
                    (type, count, payload) = (4, v.count, v.flatMap(u32))
                case .rationals(let v):
                    (type, count, payload) = (5, v.count, v.flatMap { u32($0.0) + u32($0.1) })
                case .rawPointer(let p):
                    (type, count, payload) = (4, 1, u32(p))
                case .directory(let child):
                    let off = write(child)
                    (type, count, payload) = (4, 1, u32(UInt32(off)))
                case .makerNote(let header, let child):
                    align()
                    let noteStart = buffer.count
                    buffer += header
                    _ = write(child)
                    let length = buffer.count - noteStart
                    buffer.replaceSubrange(e ..< e + 12, with: u16(tag) + u16(7) + u32(UInt32(length)) + u32(UInt32(noteStart)))
                    continue
                }
                var field = u16(tag) + u16(type) + u32(UInt32(count))
                if payload.count <= 4 {
                    field += payload + [UInt8](repeating: 0, count: 4 - payload.count)
                } else {
                    align()
                    field += u32(UInt32(buffer.count))
                    buffer += payload
                }
                buffer.replaceSubrange(e ..< e + 12, with: field)
            }
            return start
        }
    }

    // MARK: Sony

    static let sonyHeader = Array("SONY DSC ".utf8) + [0, 0, 0]

    /// A plain 0x9400 block (before enciphering) in the ILCE-1M2 layout.
    static func block9400(orientation: UInt8 = 8, imageIndex: UInt32 = 2, length: UInt8 = 0,
                          fileIndex: UInt32 = 1, littleEndian: Bool = true) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 456)
        b[0] = 0x3F   // stored as 0x33
        let w = Writer(littleEndian: littleEndian)
        b.replaceSubrange(0x12 ..< 0x16, with: w.u32(imageIndex))
        b[0x16] = length
        b.replaceSubrange(0x1A ..< 0x1E, with: w.u32(fileIndex))
        b[0x29] = orientation
        return b
    }

    /// A plain 0x9402 block (before enciphering).
    static func block9402(focusMode: UInt8 = 3, areaMode: UInt8 = 21, focusPosition: UInt8 = 148) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 400)
        b[0] = 0x29
        b[0x16] = 0x80 | focusMode
        b[0x17] = areaMode
        b[0x2D] = focusPosition
        return b
    }

    static func enciphered(_ plain: [UInt8]) -> [UInt8] { plain.map(SonyCipher.encipher) }

    static func focalPlaneAF(points: [(UInt16, UInt16)], used: UInt8? = nil, littleEndian: Bool = true) -> [UInt8] {
        let w = Writer(littleEndian: littleEndian)
        var b: [UInt8] = [1, used ?? UInt8(points.count)] + w.u16(640) + w.u16(428)
        for (x, y) in points { b += w.u16(x) + w.u16(y) }
        b += [UInt8](repeating: 0, count: max(0, 66 - b.count))
        return b
    }

    static func sonyNote(littleEndian: Bool = true, focusMode: UInt8 = 3, block9400: [UInt8]? = nil,
                         block9402: [UInt8]? = nil, afPoints: [(UInt16, UInt16)] = [(320, 240), (330, 250)]) -> Directory {
        let w = Writer(littleEndian: littleEndian)
        return Directory([
            (0x201B, .bytes([focusMode])),
            (0x201C, .bytes([0])),
            (0x2021, .bytes([0])),
            (0x2027, .shorts([8640, 5760, 4320, 2880])),
            (0x202A, .undefined(focalPlaneAF(points: afPoints, littleEndian: littleEndian))),
            (0x2037, .undefined(w.u16(189) + w.u16(192) + w.u16(257))),
            (0x9400, .undefined(enciphered(block9400 ?? Self.block9400(littleEndian: littleEndian)))),
            (0x9402, .undefined(enciphered(block9402 ?? Self.block9402(focusMode: focusMode)))),
            (0xB049, .shorts([2])),
            (0xB04A, .shorts([3])),
        ])
    }

    /// A Sony-like TIFF block: IFD0 → EXIF IFD → maker note.
    static func sonyTIFF(littleEndian: Bool = true, orientation: UInt16? = nil, header: [UInt8] = sonyHeader,
                         note: Directory? = nil, make: String = "SONY", iso: UInt16 = 200,
                         extraExif: [(UInt16, Value)] = []) -> [UInt8] {
        var exif: [(UInt16, Value)] = [
            (0x829A, .rationals([(1, 250)])),
            (0x829D, .rationals([(40, 10)])),
            (0x8827, .shorts([iso])),
            (0x9003, .ascii("2025:01:02 03:04:05")),
            (0x9011, .ascii("+01:00")),
            (0x9291, .ascii("123")),
            (0x920A, .rationals([(35, 1)])),
            (0xA002, .longs([8640])),
            (0xA003, .longs([5760])),
            (0xA405, .shorts([35])),
            (0xA434, .ascii("Test Lens 35mm")),
        ]
        exif += extraExif
        exif.sort { $0.0 < $1.0 }
        exif.append((0x927C, .makerNote(header: header, note ?? sonyNote(littleEndian: littleEndian))))
        exif.sort { $0.0 < $1.0 }
        var ifd0: [(UInt16, Value)] = [(0x010F, .ascii(make)), (0x0110, .ascii("ILCE-1M2"))]
        if let orientation { ifd0.append((0x0112, .shorts([orientation]))) }
        ifd0.append((0x8769, .directory(Directory(exif))))
        return tiff(Directory(ifd0), littleEndian: littleEndian)
    }

    // MARK: Containers

    /// JPEG: SOI, APP1 Exif, a quantisation-table segment, SOS.
    static func jpeg(tiff: [UInt8]) -> [UInt8] {
        let app1 = Array("Exif".utf8) + [0, 0] + tiff
        let length = UInt16(app1.count + 2)
        return [0xFF, 0xD8, 0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + app1
            + [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xDA, 0x00, 0x02]
    }

    private static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        be32(UInt32(payload.count + 8)) + Array(type.utf8) + payload
    }

    private static func fullBox(_ type: String, version: UInt8 = 0, flags: UInt8 = 0, _ payload: [UInt8]) -> [UInt8] {
        box(type, [version, 0, 0, flags] + payload)
    }

    static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// HEIF: ftyp, meta (pitm, iinf, iloc, iprp with irot), mdat. Item 1 is
    /// the primary image, item 2 the EXIF. `irotItem` gets the rotation;
    /// `padding` puts that many bytes in front of the EXIF in mdat.
    static func heif(tiff: [UInt8], irot: UInt8? = 1, irotItem: UInt16 = 1, padding: Int = 0,
                     ilocPayload: [UInt8]? = nil) -> [UInt8] {
        let exifPayload = be32(6) + Array("Exif".utf8) + [0, 0] + tiff
        let image = [UInt8](repeating: 0xAB, count: 32)
        func meta(mdatStart: Int) -> [UInt8] {
            let imageOffset = UInt32(mdatStart + 8)
            let exifOffset = UInt32(mdatStart + 8 + image.count + padding)
            let infe1 = fullBox("infe", version: 2, be16(1) + be16(0) + Array("hvc1".utf8) + [0])
            let infe2 = fullBox("infe", version: 2, be16(2) + be16(0) + Array("Exif".utf8) + [0])
            let iinf = fullBox("iinf", be16(2) + infe1 + infe2)
            let iloc = fullBox("iloc", ilocPayload ?? ([0x44, 0x00] + be16(2)
                + be16(1) + be16(0) + be16(1) + be32(imageOffset) + be32(UInt32(image.count))
                + be16(2) + be16(0) + be16(1) + be32(exifOffset) + be32(UInt32(exifPayload.count))))
            var ipco = box("ispe", [0, 0, 0, 0] + be32(8640) + be32(5760))
            var ipmaEntries = be16(1) + [1, 0x81]   // item 1 → ispe (essential)
            var entryCount: UInt32 = 1
            if let irot {
                ipco += box("irot", [irot])
                ipmaEntries = be16(1) + (irotItem == 1 ? [2, 0x81, 0x82] : [1, 0x81])
                if irotItem != 1 {
                    ipmaEntries += be16(irotItem) + [1, 0x82]
                    entryCount = 2
                }
            }
            let ipma = fullBox("ipma", be32(entryCount) + ipmaEntries)
            let iprp = box("iprp", box("ipco", ipco) + ipma)
            let hdlr = fullBox("hdlr", be32(0) + Array("pict".utf8) + [UInt8](repeating: 0, count: 13))
            return fullBox("meta", hdlr + fullBox("pitm", be16(1)) + iinf + iloc + iprp)
        }
        let ftyp = box("ftyp", Array("heix".utf8) + be32(0) + Array("mif1heic".utf8))
        let mdatStart = ftyp.count + meta(mdatStart: 0).count
        let mdat = box("mdat", image + [UInt8](repeating: 0, count: padding) + exifPayload)
        return ftyp + meta(mdatStart: mdatStart) + mdat
    }
}
