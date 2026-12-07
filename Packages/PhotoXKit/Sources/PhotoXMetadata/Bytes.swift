/// Bounds-checked reads over bytes from an untrusted file. Every read past
/// the end returns nil; nothing here traps on bad input.
struct Bytes {
    let storage: [UInt8]
    var littleEndian: Bool

    init(_ storage: [UInt8], littleEndian: Bool = true) {
        self.storage = storage
        self.littleEndian = littleEndian
    }

    var count: Int { storage.count }

    func contains(_ offset: Int, length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset <= storage.count - length
    }

    func u8(_ at: Int) -> UInt8? {
        contains(at, length: 1) ? storage[at] : nil
    }

    func u16(_ at: Int) -> UInt16? {
        guard contains(at, length: 2) else { return nil }
        let a = UInt16(storage[at]), b = UInt16(storage[at + 1])
        return littleEndian ? a | b << 8 : a << 8 | b
    }

    func u32(_ at: Int) -> UInt32? {
        guard contains(at, length: 4) else { return nil }
        let a = UInt32(storage[at]), b = UInt32(storage[at + 1])
        let c = UInt32(storage[at + 2]), d = UInt32(storage[at + 3])
        return littleEndian ? a | b << 8 | c << 16 | d << 24 : a << 24 | b << 16 | c << 8 | d
    }

    func u64(_ at: Int) -> UInt64? {
        guard let hi = u32(littleEndian ? at + 4 : at), let lo = u32(littleEndian ? at : at + 4) else { return nil }
        return UInt64(hi) << 32 | UInt64(lo)
    }

    /// Big-endian unsigned integer of 0, 4 or 8 bytes (ISO BMFF field sizes).
    func uintBE(_ at: Int, size: Int) -> UInt64? {
        switch size {
        case 0: return 0
        case 2: return Bytes(storage, littleEndian: false).u16(at).map(UInt64.init)
        case 4: return Bytes(storage, littleEndian: false).u32(at).map(UInt64.init)
        case 8: return Bytes(storage, littleEndian: false).u64(at)
        default: return nil
        }
    }

    func slice(_ at: Int, length: Int) -> ArraySlice<UInt8>? {
        contains(at, length: length) ? storage[at ..< at + length] : nil
    }

    func matches(_ at: Int, _ ascii: String) -> Bool {
        let expected = Array(ascii.utf8)
        guard let s = slice(at, length: expected.count) else { return false }
        return s.elementsEqual(expected)
    }
}
