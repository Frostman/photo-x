import Foundation

/// A TIFF block (`II*\0` or `MM\0*` at index 0): an ARW file, or the EXIF
/// payload of a HIF or JPG. Offsets inside it, the maker note's included,
/// are relative to its start.
///
/// When a value lies past the bytes held, it reads as absent and
/// `bytesNeeded` records how long the block would have to be. For an ARW,
/// whose block is the file itself, that tells the reader how much more to
/// read; for HIF/JPG the block is complete and the value is just absent.
final class TIFF {
    struct Entry {
        let tag: UInt16
        let type: UInt16
        let count: Int
        /// Where the value bytes start (inline values: inside the entry).
        let valueOffset: Int
        /// Value bytes, or nil when they lie past the end.
        let bytes: ArraySlice<UInt8>?
    }

    /// No real IFD comes close; a larger count means garbage.
    static let maxEntries = 1_000
    /// Larger values are never needed and treated as damage.
    static let maxValueBytes = 4 * 1024 * 1024

    let bytes: Bytes
    private(set) var bytesNeeded: Int?
    /// Each IFD is parsed once; later lookups get the same entries.
    private var directories: [Int: [UInt16: Entry]] = [:]

    init?(_ storage: [UInt8]) {
        let b = Bytes(storage)
        if b.matches(0, "II"), b.u8(2) == 42, b.u8(3) == 0 {
            bytes = Bytes(storage, littleEndian: true)
        } else if b.matches(0, "MM"), b.u8(2) == 0, b.u8(3) == 42 {
            bytes = Bytes(storage, littleEndian: false)
        } else {
            return nil
        }
    }

    var firstIFDOffset: Int? { bytes.u32(4).map(Int.init) }

    private func need(_ end: Int) {
        guard end > bytes.count, end - bytes.count <= Self.maxValueBytes * 4 else { return }
        bytesNeeded = max(bytesNeeded ?? 0, end)
    }

    private static func typeSize(_ type: UInt16) -> Int? {
        switch type {
        case 1, 2, 6, 7: 1
        case 3, 8: 2
        case 4, 9, 11, 13: 4
        case 5, 10, 12: 8
        default: nil
        }
    }

    /// The entries of the IFD at `offset`, keyed by tag (first one wins).
    /// Parsed once per block; nothing here follows pointers by itself, so a
    /// pointer loop in a file can't make it loop.
    func directory(at offset: Int) -> [UInt16: Entry] {
        guard offset >= 8 else { return [:] }
        if let cached = directories[offset] { return cached }
        let parsed = parseDirectory(at: offset)
        directories[offset] = parsed
        return parsed
    }

    private func parseDirectory(at offset: Int) -> [UInt16: Entry] {
        guard let n = bytes.u16(offset) else {
            need(offset + 2)
            return [:]
        }
        let count = Int(n)
        guard count <= Self.maxEntries else { return [:] }
        if !bytes.contains(offset + 2, length: count * 12) { need(offset + 2 + count * 12) }
        var out: [UInt16: Entry] = [:]
        for i in 0 ..< count {
            let e = offset + 2 + 12 * i
            guard let tag = bytes.u16(e), let type = bytes.u16(e + 2), let n = bytes.u32(e + 4) else { break }
            guard let unit = Self.typeSize(type), Int(n) <= Self.maxValueBytes / unit else { continue }
            let size = unit * Int(n)
            let start: Int
            if size <= 4 {
                start = e + 8
            } else {
                guard let o = bytes.u32(e + 8) else { continue }
                start = Int(o)
            }
            let value = bytes.slice(start, length: size)
            if value == nil { need(start + size) }
            if out[tag] == nil {
                out[tag] = Entry(tag: tag, type: type, count: Int(n), valueOffset: start, bytes: value)
            }
        }
        return out
    }

    // MARK: Typed values

    func uints(_ entry: Entry?) -> [UInt32] {
        guard let entry, let raw = entry.bytes else { return [] }
        let b = Bytes(Array(raw), littleEndian: bytes.littleEndian)
        switch entry.type {
        case 1, 7: return raw.map(UInt32.init)
        case 3: return (0 ..< entry.count).compactMap { b.u16($0 * 2).map(UInt32.init) }
        case 4, 13: return (0 ..< entry.count).compactMap { b.u32($0 * 4) }
        default: return []
        }
    }

    func uint(_ entry: Entry?) -> Int? { uints(entry).first.map(Int.init) }

    func fractions(_ entry: Entry?) -> [(UInt32, UInt32)] {
        guard let entry, entry.type == 5, let raw = entry.bytes else { return [] }
        let b = Bytes(Array(raw), littleEndian: bytes.littleEndian)
        return (0 ..< entry.count).compactMap { i in
            guard let n = b.u32(i * 8), let d = b.u32(i * 8 + 4) else { return nil }
            return (n, d)
        }
    }

    /// ASCII up to the first NUL, trailing spaces trimmed; nil when empty.
    func string(_ entry: Entry?) -> String? {
        guard let entry, entry.type == 2 || entry.type == 7, let raw = entry.bytes else { return nil }
        let text = raw.prefix { $0 != 0 }
        guard let s = String(bytes: text, encoding: .utf8) ?? String(bytes: text, encoding: .isoLatin1) else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}
