/// Finds the EXIF TIFF block in the first bytes of a file, by content (not
/// by extension): TIFF/ARW, JPEG (APP1 `Exif\0\0`), or HEIF (the `Exif`
/// item of ISO/IEC 23008-12).
enum ImageContainer {
    enum Location: Equatable {
        /// The TIFF block is the file itself (ARW): parse from offset 0.
        case tiffFile
        /// The TIFF block is this byte range of the file (JPEG).
        case exif(offset: Int, length: Int)
        /// A HEIF `Exif` item: a 32-bit big-endian offset to the TIFF
        /// header, then the TIFF block (`tiffBlock(inHEIFItem:)`).
        case heifExifItem(offset: Int, length: Int)
        /// The answer lies past the bytes given; read at least this many
        /// bytes from the start of the file and ask again.
        case needsPrefix(Int)
        /// No EXIF.
        case none
    }

    struct Found: Equatable {
        var location: Location
        /// HEIF `irot` of the primary item (quarter turns anticlockwise).
        var heifRotation: Int?
        /// HEIF: the first `jpeg` item (Sony's embedded thumbnail), file offsets.
        var heifThumbnail: Range<Int>?
    }

    static func locate(in prefix: [UInt8]) -> Found {
        let b = Bytes(prefix, littleEndian: false)
        if TIFF(Array(prefix.prefix(8))) != nil { return Found(location: .tiffFile) }
        if b.u8(0) == 0xFF, b.u8(1) == 0xD8 { return Found(location: jpeg(b)) }
        if b.matches(4, "ftyp") { return heif(b) }
        return Found(location: .none)
    }

    // MARK: JPEG

    private static func jpeg(_ b: Bytes) -> Location {
        var p = 2
        while true {
            guard let marker0 = b.u8(p) else { return .needsPrefix(p + 4) }
            guard marker0 == 0xFF else { return .none }
            guard let marker = b.u8(p + 1) else { return .needsPrefix(p + 4) }
            if marker == 0xFF { p += 1; continue }                       // fill byte
            if marker == 0xD9 || marker == 0xDA { return .none }         // end of image, start of scan
            if (0xD0 ... 0xD7).contains(marker) || marker == 0x01 { p += 2; continue }  // no length
            guard let length = b.u16(p + 2) else { return .needsPrefix(p + 4) }
            guard length >= 2 else { return .none }
            let end = p + 2 + Int(length)
            if marker == 0xE1 {
                guard b.contains(p + 4, length: 6) else { return .needsPrefix(p + 10) }
                if b.matches(p + 4, "Exif\0\0") {
                    let start = p + 10
                    return end > start ? .exif(offset: start, length: end - start) : .none
                }
            }
            p = end
        }
    }

    // MARK: HEIF

    private struct Box {
        let type: String
        let start: Int   // payload start
        let end: Int     // box end
    }

    /// The boxes in `start ..< end`. `truncated` is the end of the first
    /// box that runs past the bytes held.
    private static func boxes(_ b: Bytes, _ start: Int, _ end: Int) -> (boxes: [Box], truncated: Int?) {
        var out: [Box] = []
        var p = start
        while p + 8 <= end {
            guard let size32 = b.u32(p), let typeBytes = b.slice(p + 4, length: 4) else { return (out, p + 16) }
            var size = Int(size32), header = 8
            if size32 == 1 {
                guard let large = b.u64(p + 8), large <= UInt64(Int.max / 2) else { return (out, p + 16) }
                size = Int(large)
                header = 16
            } else if size32 == 0 {
                size = end - p
            }
            guard size >= header, p <= Int.max / 2 - size else { return (out, nil) }
            let type = String(decoding: typeBytes, as: UTF8.self)
            if p + size > b.count { return (out + [Box(type: type, start: p + header, end: p + size)], p + size) }
            out.append(Box(type: type, start: p + header, end: p + size))
            p += size
        }
        return (out, nil)
    }

    private static func heif(_ b: Bytes) -> Found {
        let top = boxes(b, 0, Int.max / 4)
        guard let meta = top.boxes.first(where: { $0.type == "meta" }) else {
            // meta comes right after ftyp in practice; past the bytes held, ask for more.
            if let t = top.truncated, top.boxes.allSatisfy({ $0.type != "mdat" }) { return Found(location: .needsPrefix(t)) }
            return Found(location: .none)
        }
        if meta.end > b.count { return Found(location: .needsPrefix(meta.end)) }
        let children = boxes(b, meta.start + 4, meta.end).boxes   // meta is a FullBox

        var primary: UInt32?
        var exifItem: UInt32?
        var jpegItem: UInt32?
        var extents: [UInt32: [(offset: Int, length: Int)]] = [:]
        var properties: [Box] = []
        var associations: [UInt32: [Int]] = [:]

        for box in children {
            switch box.type {
            case "pitm":
                primary = (b.u8(box.start) == 0) ? b.u16(box.start + 4).map(UInt32.init) : b.u32(box.start + 4)
            case "iinf":
                exifItem = itemID(b, box, type: "Exif")
                jpegItem = itemID(b, box, type: "jpeg")
            case "iloc":
                extents = itemLocations(b, box)
            case "iprp":
                for p in boxes(b, box.start, box.end).boxes {
                    if p.type == "ipco" { properties = boxes(b, p.start, p.end).boxes }
                    if p.type == "ipma" { associations = propertyAssociations(b, p) }
                }
            default:
                break
            }
        }

        var rotation: Int?
        if let primary, let indexes = associations[primary] {
            for i in indexes where i >= 1 && i <= properties.count && properties[i - 1].type == "irot" {
                rotation = b.u8(properties[i - 1].start).map { Int($0 & 3) }
            }
        }
        var thumbnail: Range<Int>?
        if let jpegItem, let ext = extents[jpegItem], ext.count == 1, let t = ext.first, t.length > 0 {
            thumbnail = t.offset ..< t.offset + t.length
        }
        guard let exifItem, let ext = extents[exifItem], ext.count == 1, let first = ext.first,
              first.length > 12 else { return Found(location: .none, heifRotation: rotation, heifThumbnail: thumbnail) }
        return Found(location: .heifExifItem(offset: first.offset, length: first.length),
                     heifRotation: rotation, heifThumbnail: thumbnail)
    }

    /// The TIFF block inside a HEIF `Exif` item, or nil when the item is
    /// malformed.
    static func tiffBlock(inHEIFItem item: [UInt8]) -> [UInt8]? {
        guard let skip = Bytes(item, littleEndian: false).u32(0) else { return nil }
        let start = 4 + Int(skip)
        guard start <= item.count - 8 else { return nil }
        return Array(item[start...])
    }

    /// The first item of `type` in `iinf`.
    private static func itemID(_ b: Bytes, _ iinf: Box, type: String) -> UInt32? {
        guard let version = b.u8(iinf.start) else { return nil }
        let entriesStart = iinf.start + 4 + (version == 0 ? 2 : 4)
        for infe in boxes(b, entriesStart, iinf.end).boxes where infe.type == "infe" {
            guard let v = b.u8(infe.start), v >= 2 else { continue }
            let idSize = v == 2 ? 2 : 4
            let id: UInt32? = idSize == 2 ? b.u16(infe.start + 4).map(UInt32.init) : b.u32(infe.start + 4)
            if let id, b.matches(infe.start + 4 + idSize + 2, type) { return id }
        }
        return nil
    }

    private static func itemLocations(_ b: Bytes, _ iloc: Box) -> [UInt32: [(offset: Int, length: Int)]] {
        guard let version = b.u8(iloc.start), version <= 2,
              let sizes1 = b.u8(iloc.start + 4), let sizes2 = b.u8(iloc.start + 5) else { return [:] }
        let offsetSize = Int(sizes1 >> 4), lengthSize = Int(sizes1 & 15), baseSize = Int(sizes2 >> 4)
        let indexSize = version >= 1 ? Int(sizes2 & 15) : 0
        var p = iloc.start + 6
        let itemCount: Int
        if version < 2 {
            guard let n = b.u16(p) else { return [:] }
            itemCount = Int(n); p += 2
        } else {
            guard let n = b.u32(p) else { return [:] }
            itemCount = Int(n); p += 4
        }
        var out: [UInt32: [(offset: Int, length: Int)]] = [:]
        // An extent entry that takes no bytes can't advance: a damaged box.
        let extentBytes = indexSize + offsetSize + lengthSize
        for _ in 0 ..< min(itemCount, 10_000) {
            guard p < iloc.end else { break }
            let id: UInt32
            if version < 2 {
                guard let v = b.u16(p) else { break }
                id = UInt32(v); p += 2
            } else {
                guard let v = b.u32(p) else { break }
                id = v; p += 4
            }
            var method = 0
            if version >= 1 {
                guard let v = b.u16(p) else { break }
                method = Int(v & 15); p += 2
            }
            p += 2   // data reference index
            guard let base = b.uintBE(p, size: baseSize), let extentCount = b.u16(p + baseSize) else { break }
            p += baseSize + 2
            // Real files have one extent or a few; never more than the box holds.
            guard extentCount <= 64, extentCount == 0 || extentBytes > 0,
                  p + Int(extentCount) * extentBytes <= iloc.end else { return out }
            var list: [(offset: Int, length: Int)] = []
            for _ in 0 ..< Int(extentCount) {
                p += indexSize
                guard let o = b.uintBE(p, size: offsetSize), let l = b.uintBE(p + offsetSize, size: lengthSize),
                      base <= UInt64(Int.max / 4), o <= UInt64(Int.max / 4), l <= UInt64(Int.max / 4) else { return out }
                p += offsetSize + lengthSize
                list.append((Int(base + o), Int(l)))
            }
            if method == 0 { out[id] = list }   // file offsets; other methods aren't used for EXIF here
        }
        return out
    }

    private static func propertyAssociations(_ b: Bytes, _ ipma: Box) -> [UInt32: [Int]] {
        guard let version = b.u8(ipma.start), let flags = b.u8(ipma.start + 3),
              let count = b.u32(ipma.start + 4) else { return [:] }
        var p = ipma.start + 8
        var out: [UInt32: [Int]] = [:]
        for _ in 0 ..< min(Int(count), 10_000) {
            let id: UInt32
            if version < 1 {
                guard let v = b.u16(p) else { break }
                id = UInt32(v); p += 2
            } else {
                guard let v = b.u32(p) else { break }
                id = v; p += 4
            }
            guard let n = b.u8(p) else { break }
            p += 1
            var indexes: [Int] = []
            for _ in 0 ..< Int(n) {
                if flags & 1 != 0 {
                    guard let v = b.u16(p) else { break }
                    indexes.append(Int(v & 0x7FFF)); p += 2
                } else {
                    guard let v = b.u8(p) else { break }
                    indexes.append(Int(v & 0x7F)); p += 1
                }
            }
            out[id] = indexes
        }
        return out
    }
}
