import Foundation
import PhotoXModel

/// One frame's record from a clip's per-frame data track (`rtmd`). The set
/// structure and the standard tags are SMPTE RDD 18:2012 (a public
/// document); which tags the A1 II writes was measured in our own clips.
/// Every record also holds the camera's serial number: only the fields
/// below are taken, and the bytes are never logged or stored. The focus
/// frame's tags are in no document: found in our clips' bytes and checked
/// against where the subject is in the picture.
struct FrameData: Sendable, Equatable {
    var exposure = Exposure()
    /// Focus position in metres from the image plane, from the lens's
    /// position; infinity when focused there.
    var focusDistance: Double?
    /// The focus frame, in unit coordinates; nil when the camera wrote none.
    var focusFrame: ClipFocusReader.Box?
    /// As written: the corner, the size, and the space both are in.
    private var corner: (x: Int, y: Int)?, size: (x: Int, y: Int)?, space: (x: Int, y: Int)?

    /// nil when `bytes` isn't a frame record.
    init?(_ bytes: [UInt8]) {
        let b = Bytes(bytes, littleEndian: false)
        // Its own first number is the header's length.
        guard let header = b.u16(0), header >= 4, header <= 256 else { return nil }
        var at = Int(header), sets = 0
        while let key = b.slice(at, length: 16), key.starts(with: Self.setKey) {
            guard let (length, start) = Self.length(b, at: at + 16), b.contains(start, length: length) else { break }
            Self.items(b, start, start + length) { tag, from, count in take(tag, b, from, count) }
            at = start + length
            sets += 1
        }
        guard sets > 0 else { return nil }
        focusFrame = Self.box(corner, size, in: space)
    }

    static func == (a: FrameData, b: FrameData) -> Bool {
        a.exposure == b.exposure && a.focusDistance == b.focusDistance && a.focusFrame == b.focusFrame
    }

    /// nil when anything doesn't add up: no value (all ones), outside its
    /// space, or the whole of it (the camera's way to say "no frame").
    static func box(_ corner: (x: Int, y: Int)?, _ size: (x: Int, y: Int)?, in space: (x: Int, y: Int)?) -> ClipFocusReader.Box? {
        guard let corner, let size, let space, space.x > 0, space.y > 0, space.x < 0xFFFF, space.y < 0xFFFF,
              size.x > 0, size.y > 0, corner.x + size.x <= space.x, corner.y + size.y <= space.y,
              size.x < space.x || size.y < space.y else { return nil }
        let (w, h) = (Double(space.x), Double(space.y))
        return ClipFocusReader.Box(x: Double(corner.x) / w, y: Double(corner.y) / h, width: Double(size.x) / w, height: Double(size.y) / h)
    }

    /// The first bytes of every set's key.
    static let setKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x53, 0x01, 0x01, 0x0C, 0x02, 0x01, 0x01]

    /// A BER length and where the value starts.
    private static func length(_ b: Bytes, at: Int) -> (Int, Int)? {
        guard let first = b.u8(at) else { return nil }
        if first < 0x80 { return (Int(first), at + 1) }
        let count = Int(first & 0x7F)
        guard (1 ... 4).contains(count), let digits = b.slice(at + 1, length: count) else { return nil }
        return (digits.reduce(0) { $0 << 8 | Int($1) }, at + 1 + count)
    }

    private static func items(_ b: Bytes, _ from: Int, _ to: Int, _ body: (UInt16, Int, Int) -> Void) {
        var at = from
        while at + 4 <= to, let tag = b.u16(at), let count = b.u16(at + 2), at + 4 + Int(count) <= to {
            body(tag, at + 4, Int(count))
            at += 4 + Int(count)
        }
    }

    private mutating func take(_ tag: UInt16, _ b: Bytes, _ at: Int, _ count: Int) {
        func pair() -> (x: Int, y: Int)? {
            guard let x = b.u16(at), let y = b.u16(at + 2) else { return nil }
            return (Int(x), Int(y))
        }
        switch (tag, count) {
        case (0xE54B, 4): corner = pair()
        case (0xE54C, 4): size = pair()
        case (0xE572, 4): space = pair()
        case (0x8000, 2):   // Iris: 2^(8·(1 − v/65536))
            if let v = b.u16(at) { exposure.fNumber = (pow(2, 8 * (1 - Double(v) / 65536)) * 10).rounded() / 10 }
        case (0x8001, 2):
            if let v = b.u16(at) { focusDistance = Self.metres(v) }
        case (0x8004, 2):   // Same coding, metres on a full frame
            if let mm = b.u16(at).flatMap(Self.metres).map({ $0 * 1000 }), mm > 0, mm < 10_000 { exposure.focalLength35mm = Int(mm.rounded()) }
        case (0x8005, 2):
            if let mm = b.u16(at).flatMap(Self.metres).map({ $0 * 1000 }), mm > 0, mm < 10_000 { exposure.focalLength = (mm * 10).rounded() / 10 }
        case (0x8109, 8):
            if let n = b.u32(at), let d = b.u32(at + 4), n > 0, d > 0 { exposure.exposureTime = Fraction(n, d) }
        case (0x810B, 2):
            if let v = b.u16(at), v > 0 { exposure.iso = Int(v) }
        default: break
        }
    }

    /// RDD 18's distance: a 4-bit signed power of ten and a 12-bit number.
    static func metres(_ v: UInt16) -> Double? {
        let mantissa = Int(v & 0x0FFF)
        var exponent = Int(v >> 12)
        if exponent > 7 { exponent -= 16 }
        guard mantissa > 0 else { return nil }
        let value = Double(mantissa) * pow(10, Double(exponent))
        // The largest it can say (over 65 km) means infinity.
        return value > 65_000 ? .infinity : value
    }
}
