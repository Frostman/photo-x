import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXMetadata

/// Containers, read counts and damaged input, all on synthetic files.
struct ReaderTests {
    private let folder = URL(fileURLWithPath: "/card/DCIM/100MSDCF")

    private func read(_ name: String, _ bytes: [UInt8]) throws -> (PhotoMetadata?, MemoryFileSystem.Counts) {
        let fs = MemoryFileSystem()
        fs.add(folder.appending(path: name).path, data: Data(bytes))
        let m = try MetadataReader.read(folder.appending(path: name), using: fs)
        return (m, fs.counts)
    }

    @Test func heifInOneRead() throws {
        let (m, counts) = try read("DSC04176.HIF", Synthetic.heif(tiff: Synthetic.sonyTIFF()))
        #expect(m?.model == "ILCE-1M2")
        #expect(m?.heifRotation == 1)
        #expect(m?.orientation == nil)
        #expect(m?.sony?.cameraOrientation == .left)
        #expect(m?.displayOrientation == .left)
        #expect(counts.reads["DSC04176.HIF"] == 1)
    }

    @Test func heifRotationOnlyFromThePrimaryItem() throws {
        let (m, _) = try read("A.HIF", Synthetic.heif(tiff: Synthetic.sonyTIFF(), irot: 3, irotItem: 7))
        #expect(m?.heifRotation == nil)
        let (n, _) = try read("B.HIF", Synthetic.heif(tiff: Synthetic.sonyTIFF(), irot: nil))
        #expect(n?.heifRotation == nil)
        #expect(n?.model == "ILCE-1M2")
    }

    /// A damaged iloc whose extents take no bytes: 10,000 items claiming
    /// 65,535 extents each. Read as is, that's billions of entries; it must
    /// be refused quickly instead.
    @Test func aDamagedItemLocationBoxIsRefused() throws {
        var payload: [UInt8] = [0x00, 0x00] + Synthetic.be16(10_000)
        for id in 1 ... 10_000 { payload += Synthetic.be16(UInt16(id)) + Synthetic.be16(0) + Synthetic.be16(0xFFFF) }
        let started = Date()
        let (m, _) = try read("BAD.HIF", Synthetic.heif(tiff: Synthetic.sonyTIFF(), ilocPayload: payload))
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(m?.model == nil, "no EXIF from a damaged box")
    }

    @Test func heifWithExifPastThePrefixTakesASecondRead() throws {
        let padding = MetadataReader.prefixLength + 1000
        let (m, counts) = try read("FAR.HIF", Synthetic.heif(tiff: Synthetic.sonyTIFF(), padding: padding))
        #expect(m?.sony?.sequenceNumber == 3)
        #expect(counts.reads["FAR.HIF"] == 2)
    }

    @Test func jpegInOneRead() throws {
        let (m, counts) = try read("DSC00060.JPG", Synthetic.jpeg(tiff: Synthetic.sonyTIFF(orientation: 1)))
        #expect(m?.orientation == .up)
        #expect(m?.sony?.focalPlaneAF?.points.count == 2)
        #expect(counts.reads["DSC00060.JPG"] == 1)
    }

    @Test func arwInOneRead() throws {
        var file = Synthetic.sonyTIFF(orientation: 8)
        file += [UInt8](repeating: 0, count: 1_000_000)   // image data after the metadata
        let (m, counts) = try read("DSC04176.ARW", file)
        #expect(m?.orientation == .left)
        #expect(m?.sony?.afAreaMode == 21)
        #expect(counts.reads["DSC04176.ARW"] == 1)
        #expect(counts.bytesRead["DSC04176.ARW"] == MetadataReader.prefixLength)
    }

    @Test func arwWhoseMakerNoteRunsPastThePrefixTakesASecondRead() throws {
        // A maker note placed after 300 KB of other data.
        let filler = Synthetic.Value.undefined([UInt8](repeating: 0x11, count: 300_000))
        let exif = Synthetic.Directory([
            (0x9003, .ascii("2025:01:02 03:04:05")),
            (0xA000, filler),
            (0x927C, .makerNote(header: [], Synthetic.sonyNote())),
        ])
        let tiff = Synthetic.tiff(.init([(0x010F, .ascii("SONY")), (0x8769, .directory(exif))]))
        let (m, counts) = try read("FAR.ARW", tiff + [UInt8](repeating: 0, count: 500_000))
        #expect(m?.sony?.sequenceNumber == 3)
        #expect(m?.sony?.cameraOrientation == .left)
        #expect(counts.reads["FAR.ARW"] == 2)
    }

    @Test func notAnImage() throws {
        let (m, counts) = try read("notes.txt", Array("hello".utf8))
        #expect(m == nil)
        #expect(counts.reads["notes.txt"] == 1)
    }

    @Test func readErrorsPassThrough() {
        let fs = MemoryFileSystem()
        let url = folder.appending(path: "GONE.HIF")
        fs.fail(url.path, with: FileSystemError(.read, name: "GONE.HIF", code: EIO))
        #expect(throws: FileSystemError(.read, name: "GONE.HIF", code: EIO)) {
            try MetadataReader.read(url, using: fs)
        }
    }

    // MARK: Damaged input

    private static let samples: [(String, [UInt8])] = [
        ("heif", Synthetic.heif(tiff: Synthetic.sonyTIFF())),
        ("jpeg", Synthetic.jpeg(tiff: Synthetic.sonyTIFF(orientation: 1))),
        ("tiff-le", Synthetic.sonyTIFF(orientation: 6)),
        ("tiff-be", Synthetic.sonyTIFF(littleEndian: false, orientation: 3)),
    ]

    /// Every prefix of every sample parses without trapping.
    @Test func truncatedAtEveryByte() {
        for (_, bytes) in Self.samples {
            for n in 0 ... bytes.count {
                _ = MetadataReader.parse(prefix: Data(bytes.prefix(n)))
                _ = ExifParser.parse(tiff: Array(bytes.prefix(n)))
            }
        }
    }

    /// Random byte flips never trap (fixed seed, so failures reproduce).
    @Test func randomDamage() {
        var rng = SplitMix64(seed: 0x5EED_1234)
        for (_, bytes) in Self.samples {
            for _ in 0 ..< 1_500 {
                var damaged = bytes
                for _ in 0 ..< Int(rng.next() % 8) + 1 {
                    let i = Int(rng.next() % UInt64(damaged.count))
                    damaged[i] = UInt8(truncatingIfNeeded: rng.next())
                }
                _ = MetadataReader.parse(prefix: Data(damaged))
            }
        }
    }

    @Test func hugeCountsAreRejected() throws {
        // An IFD claiming 60,000 entries, and an entry claiming 2^31 values.
        var tiff: [UInt8] = Array("II".utf8) + [42, 0, 8, 0, 0, 0] + [0x60, 0xEA]
        tiff += [UInt8](repeating: 0, count: 64)
        #expect(ExifParser.parse(tiff: tiff)?.metadata.make == nil)
        var one: [UInt8] = Array("II".utf8) + [42, 0, 8, 0, 0, 0] + [1, 0]
        one += [0x0F, 0x01, 2, 0, 0, 0, 0, 0x80, 16, 0, 0, 0] + [0, 0, 0, 0]
        let r = try #require(ExifParser.parse(tiff: one))
        #expect(r.metadata.make == nil)
        #expect(r.bytesNeeded == nil, "an absurd size must not ask for more bytes")
    }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
