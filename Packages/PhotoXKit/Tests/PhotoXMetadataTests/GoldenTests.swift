import Foundation
import ImageIO
import Synchronization
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXMetadata

/// The native reader against exiftool's raw values (`just kit-golden`) on
/// the repo's local `sample/` shoot. Read-only. Skipped, with the reason,
/// when `sample/` or the golden file is absent.
struct GoldenTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // PhotoXMetadataTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // PhotoXKit
        .deletingLastPathComponent()   // Packages
        .deletingLastPathComponent()   // repo root
    static let sample = repo.appending(path: "sample")
    static let goldenURL = repo.appending(path: "build/kit/golden/metadata.json")

    /// An exiftool value: text, or a number (`-n` prints most values as numbers).
    enum Expected: Sendable {
        case text(String)
        case number(Double)
    }

    /// Skipped only when the inputs are missing; a damaged golden file fails.
    static let available = FileManager.default.fileExists(atPath: goldenURL.path)
        && FileManager.default.fileExists(atPath: sample.path)

    static let golden: [String: [String: Expected]]? = {
        guard let data = try? Data(contentsOf: goldenURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let files = json["files"] as? [String: [String: Any]] else { return nil }
        return files.mapValues { tags in
            tags.compactMapValues { value -> Expected? in
                if let s = value as? String { return .text(s) }
                if let n = value as? NSNumber { return .number(n.doubleValue) }
                return nil
            }
        }
    }()

    @Test(.enabled(if: available, "needs sample/ and build/kit/golden/metadata.json (just kit-golden)"))
    func readerMatchesExiftool() throws {
        let golden = try #require(Self.golden, "build/kit/golden/metadata.json is unreadable; run: just kit-golden")
        let fs = LocalFileSystem()
        // Every photo file in sample/, from the folder itself: one missing
        // from the golden file fails instead of silently not being checked.
        let photos = try fs.names(in: Self.sample)
            .filter { PhotoFile.Role(fileName: $0).map { $0 == .raw || $0 == .compressed } ?? false }
            .sorted()
        #expect(Set(photos) == Set(golden.keys), "golden file is stale; run: just kit-golden")
        var compared = 0
        var perTag: [String: Int] = [:]
        var mismatches: [String] = []
        for name in photos {
            let expected = try #require(golden[name], "\(name) has no golden values; run: just kit-golden")
            let m = try #require(try MetadataReader.read(Self.sample.appending(path: name), using: fs), "\(name)")
            let ours = Self.values(m)
            for key in Set(expected.keys).union(ours.keys).sorted() {
                compared += 1
                perTag[key, default: 0] += 1
                if !Self.same(ours[key], expected[key]) {
                    mismatches.append("\(name) \(key): ours \(String(describing: ours[key])), exiftool \(String(describing: expected[key]))")
                }
            }
        }
        #expect(photos.count >= 100, "sample/ should hold the full test shoot")
        #expect(compared >= 4_000)
        // Every field PhotoX uses was checked on real files, not just present in code.
        let fields = ["IFD0:Make", "IFD0:Model", "IFD0:Orientation", "ExifIFD:LensModel",
                      "ExifIFD:DateTimeOriginal", "ExifIFD:SubSecTimeOriginal", "ExifIFD:OffsetTimeOriginal",
                      "ExifIFD:ExposureTime", "ExifIFD:FNumber", "ExifIFD:ISO", "ExifIFD:FocalLength",
                      "ExifIFD:FocalLengthIn35mmFormat", "ExifIFD:ExifImageWidth", "ExifIFD:ExifImageHeight",
                      "QuickTime:Rotation", "Sony:SequenceNumber", "Sony:ReleaseMode", "Sony:FocusMode",
                      "Sony:AFAreaModeSetting", "Sony:AFTracking", "Sony:AFAreaMode", "Sony:FocusPosition2",
                      "Sony:CameraOrientation", "Sony:SequenceImageNumber", "Sony:SequenceFileNumber",
                      "Sony:SequenceLength", "Sony:FocusLocation", "Sony:FocusFrameSize",
                      "Sony:FocalPlaneAFPointsUsed", "Sony:FocalPlaneAFPointArea"]
            + (1 ... 12).map { "Sony:FocalPlaneAFPointLocation\($0)" }   // the sample's most is 12
        for field in fields {
            #expect(perTag[field, default: 0] > 0, "\(field) never compared")
        }
        #expect(mismatches.isEmpty, "\(mismatches.prefix(20).joined(separator: "\n"))")
    }

    /// HIF/JPG and ARW of one photo carry the same maker-note values.
    @Test(.enabled(if: available, "needs sample/ and build/kit/golden/metadata.json (just kit-golden)"))
    func compressedAndRawAgree() throws {
        let fs = LocalFileSystem()
        let names = try #require(Self.golden, "build/kit/golden/metadata.json is unreadable; run: just kit-golden").keys
        var pairs = 0
        for raw in names where raw.uppercased().hasSuffix(".ARW") {
            let stem = String(raw.dropLast(4))
            guard let other = names.first(where: { $0 != raw && $0.hasPrefix(stem + ".") }) else { continue }
            let a = try MetadataReader.read(Self.sample.appending(path: raw), using: fs)
            let b = try MetadataReader.read(Self.sample.appending(path: other), using: fs)
            #expect(a?.sony == b?.sony, "\(stem)")
            #expect(a?.exposure == b?.exposure, "\(stem)")
            #expect(a?.captureTime == b?.captureTime, "\(stem)")
            #expect(a?.displayOrientation == b?.displayOrientation, "\(stem)")
            pairs += 1
        }
        #expect(pairs >= 50)
    }

    // MARK: Our values under exiftool's names (-G1 -n)

    static func values(_ m: PhotoMetadata) -> [String: Any] {
        var v: [String: Any] = [:]
        v["IFD0:Make"] = m.make
        v["IFD0:Model"] = m.model
        v["IFD0:Orientation"] = m.orientation?.rawValue
        v["ExifIFD:LensModel"] = m.lensModel
        if let t = m.captureTime {
            v["ExifIFD:DateTimeOriginal"] = String(format: "%04d:%02d:%02d %02d:%02d:%02d",
                                                   t.year, t.month, t.day, t.hour, t.minute, t.second)
            v["ExifIFD:SubSecTimeOriginal"] = t.subsecondDigits
            v["ExifIFD:OffsetTimeOriginal"] = t.utcOffsetMinutes.map {
                String(format: "%@%02d:%02d", $0 < 0 ? "-" : "+", abs($0) / 60, abs($0) % 60)
            }
        }
        v["ExifIFD:ExposureTime"] = m.exposure.exposureTime?.value
        v["ExifIFD:FNumber"] = m.exposure.fNumber
        v["ExifIFD:ISO"] = m.exposure.iso
        v["ExifIFD:FocalLength"] = m.exposure.focalLength
        v["ExifIFD:FocalLengthIn35mmFormat"] = m.exposure.focalLength35mm
        v["ExifIFD:ExifImageWidth"] = m.pixelSize?.width
        v["ExifIFD:ExifImageHeight"] = m.pixelSize?.height
        v["QuickTime:Rotation"] = m.heifRotation
        guard let s = m.sony else { return v.compactMapValues { $0 } }
        v["Sony:SequenceNumber"] = s.sequenceNumber
        v["Sony:ReleaseMode"] = s.releaseMode
        v["Sony:FocusMode"] = s.focusMode
        v["Sony:AFAreaModeSetting"] = s.afAreaModeSetting
        v["Sony:AFTracking"] = s.afTracking
        v["Sony:AFAreaMode"] = s.afAreaMode
        v["Sony:FocusPosition2"] = s.focusPosition
        v["Sony:CameraOrientation"] = s.cameraOrientation?.rawValue
        // exiftool prints these two as the raw value + 1 (measured on every
        // sample file); PhotoXKit keeps the raw value.
        v["Sony:SequenceImageNumber"] = s.sequenceImageIndex.map { $0 + 1 }
        v["Sony:SequenceFileNumber"] = s.sequenceFileIndex.map { $0 + 1 }
        v["Sony:SequenceLength"] = s.sequenceLength
        if let l = s.focusLocation {
            v["Sony:FocusLocation"] = "\(l.imageSize.width) \(l.imageSize.height) \(l.point.x) \(l.point.y)"
        }
        if let f = s.focusFrameSize {
            v["Sony:FocusFrameSize"] = "\(f.size.width) \(f.size.height) \(f.flag)"
        }
        if let af = s.focalPlaneAF {
            v["Sony:FocalPlaneAFPointsUsed"] = af.points.count
            if !af.points.isEmpty { v["Sony:FocalPlaneAFPointArea"] = "\(af.grid.width) \(af.grid.height)" }
            for (i, p) in af.points.enumerated() { v["Sony:FocalPlaneAFPointLocation\(i + 1)"] = "\(p.x) \(p.y)" }
        }
        return v.compactMapValues { $0 }
    }

    static func same(_ ours: Any?, _ theirs: Expected?) -> Bool {
        switch (ours, theirs) {
        case (nil, nil): return true
        case (let a as String, .text(let b)?): return a == b
        case (let a as String, .number(let b)?):   // exiftool prints "123" as a number
            return Double(a) == b
        case (let a as Int, .number(let b)?): return Double(a) == b
        case (let a as Double, .number(let b)?): return abs(a - b) <= 1e-6 * max(1, abs(b))
        default: return false
        }
    }

    /// Every photo in sample/ yields its embedded thumbnail, a JPEG that
    /// decodes to a small image, with metadata, from one read.
    @Test(.enabled(if: available, "needs sample/ and build/kit/golden/metadata.json (just kit-golden)"))
    func everySamplePhotoHasAThumbnailFromOneRead() throws {
        let golden = try #require(Self.golden, "build/kit/golden/metadata.json is unreadable; run: just kit-golden")
        let fs = CountingFileSystem()
        for name in golden.keys.sorted() {
            let header = try #require(try MetadataReader.header(Self.sample.appending(path: name), using: fs), "\(name)")
            let jpeg = try #require(header.thumbnail, "\(name) has no thumbnail")
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let width = try #require(props[kCGImagePropertyPixelWidth] as? Int)
            #expect((100 ... 640).contains(width), "\(name): \(width) px")
            #expect(fs.reads(name) == 1, "\(name): \(fs.reads(name)) reads")
            if name.uppercased().hasSuffix(".ARW") {
                // ILCE-1M2: thumbnail, 1616×1080, full size. ILCE-6400: two.
                let expected = header.metadata.model == "ILCE-1M2" ? 3 : 2
                #expect(header.embeddedJPEGs.count == expected, "\(name)")
            }
        }
    }
}

/// `LocalFileSystem`, counting reads per file name.
final class CountingFileSystem: FileSystem {
    private let base = LocalFileSystem()
    private let counts = Mutex<[String: Int]>([:])
    func reads(_ name: String) -> Int { counts.withLock { $0[name, default: 0] } }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        counts.withLock { $0[file.lastPathComponent, default: 0] += 1 }
        return try base.read(file, offset: offset, length: length)
    }
}
