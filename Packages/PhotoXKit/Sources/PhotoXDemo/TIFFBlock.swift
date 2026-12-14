/// Writes little-endian TIFF structures: the EXIF block of a demo JPG and
/// the demo DNGs. Offsets are from the start of the block, as TIFF (and
/// Sony's maker note) expect.
struct TIFFBlock {
    indirect enum Value {
        case ascii(String)
        case bytes([UInt8])          // type 1 (BYTE)
        case undefined([UInt8])      // type 7
        case shorts([UInt16])
        case longs([UInt32])
        case rationals([(UInt32, UInt32)])
        case signedRationals([(Int32, Int32)])
        case directory(Directory)    // LONG pointer to a sub-IFD
        /// A maker note: `header` bytes, then the directory, as one UNDEFINED value.
        case makerNote(header: [UInt8], Directory)
        /// A LONG holding the offset of `bytes`, written into the block (an
        /// embedded JPEG for JPEGInterchangeFormat).
        case offsetOf([UInt8])
    }

    struct Directory {
        var entries: [(UInt16, Value)]
        init(_ entries: [(UInt16, Value)]) { self.entries = entries.sorted { $0.0 < $1.0 } }
    }

    private(set) var buffer: [UInt8] = Array("II".utf8) + [42, 0, 0, 0, 0, 0]

    /// Where `leading` bytes start: right after the 8-byte header.
    static let leadingOffset = 8

    /// A block whose first IFD is `ifd0`. `leading` (a DNG's strip of
    /// pixels) goes before the IFD, at `leadingOffset`, so the IFD can point
    /// at it without patching.
    /// `ifd1`, if given, follows IFD0 in the chain (a JPG's thumbnail IFD).
    init(_ ifd0: Directory, ifd1: Directory? = nil, leading: [UInt8] = []) {
        buffer += leading
        let first = write(ifd0)
        patch32(4, UInt32(first))
        if let ifd1 {
            let second = write(ifd1)
            patch32(first + 2 + 12 * ifd0.entries.count, UInt32(second))
        }
    }

    private mutating func patch32(_ at: Int, _ v: UInt32) {
        buffer.replaceSubrange(at ..< at + 4, with: Self.u32(v))
    }

    static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }

    private mutating func align() { if buffer.count % 2 == 1 { buffer.append(0) } }

    /// Writes `dir` at the end; returns its offset.
    private mutating func write(_ dir: Directory) -> Int {
        align()
        let start = buffer.count
        buffer += Self.u16(UInt16(dir.entries.count))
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
                (type, count, payload) = (3, v.count, v.flatMap(Self.u16))
            case .longs(let v):
                (type, count, payload) = (4, v.count, v.flatMap(Self.u32))
            case .rationals(let v):
                (type, count, payload) = (5, v.count, v.flatMap { Self.u32($0.0) + Self.u32($0.1) })
            case .signedRationals(let v):
                (type, count, payload) = (10, v.count, v.flatMap { Self.u32(UInt32(bitPattern: $0.0)) + Self.u32(UInt32(bitPattern: $0.1)) })
            case .directory(let child):
                let off = write(child)
                (type, count, payload) = (4, 1, Self.u32(UInt32(off)))
            case .offsetOf(let bytes):
                align()
                let off = buffer.count
                buffer += bytes
                (type, count, payload) = (4, 1, Self.u32(UInt32(off)))
            case .makerNote(let header, let child):
                align()
                let noteStart = buffer.count
                buffer += header
                _ = write(child)
                let length = buffer.count - noteStart
                buffer.replaceSubrange(e ..< e + 12, with: Self.u16(tag) + Self.u16(7) + Self.u32(UInt32(length)) + Self.u32(UInt32(noteStart)))
                continue
            }
            var field = Self.u16(tag) + Self.u16(type) + Self.u32(UInt32(count))
            if payload.count <= 4 {
                field += payload + [UInt8](repeating: 0, count: 4 - payload.count)
            } else {
                align()
                field += Self.u32(UInt32(buffer.count))
                buffer += payload
            }
            buffer.replaceSubrange(e ..< e + 12, with: field)
        }
        return start
    }
}
