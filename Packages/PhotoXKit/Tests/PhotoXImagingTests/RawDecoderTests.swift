import CoreGraphics
import Foundation
import PhotoXFiles
import PhotoXImaging
import PhotoXMetadata
import PhotoXModel
import Testing

/// Needs the local `sample/` shoot (read-only); skipped without it. The iOS
/// route is also checked on the simulators (the app's RawLoadingTests).
struct RawDecoderTests {
    static let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
    static let hasSample = FileManager.default.fileExists(atPath: sample.appending(path: "DSC08866.ARW").path)

    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"), arguments: ["DSC04176", "DSC08866"])
    func decodesUprightAtScreenSize(stem: String) throws {
        let url = Self.sample.appending(path: "\(stem).ARW")
        let data = try LocalFileSystem().read(url, offset: 0, length: 512 << 20)
        let image = try RawDecoder.decode(data, maxPixelSize: 1200)
        #expect(max(image.width, image.height) <= 1200)
        #expect(max(image.width, image.height) >= 1100)
        // DSC08866 is a portrait frame (orientation 8): upright means taller.
        if stem == "DSC08866" { #expect(image.height > image.width) } else { #expect(image.width > image.height) }
    }

    /// A screen-size decode tells the full size, upright: what a full-size
    /// decode makes (100% while the RAW shows is measured by it).
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"), arguments: ["DSC04176", "DSC08866"])
    func aSmallDecodeTellsTheFullSize(stem: String) throws {
        let url = Self.sample.appending(path: "\(stem).ARW")
        let data = try LocalFileSystem().read(url, offset: 0, length: 512 << 20)
        let small = try RawDecoder.decodeSized(data, maxPixelSize: 800)
        let full = try RawDecoder.decodeSized(data)
        #expect(max(small.image.width, small.image.height) <= 800)
        #expect(small.fullSize == CGSize(width: full.image.width, height: full.image.height), "\(stem): \(small.fullSize)")
        #expect(full.fullSize == small.fullSize)
    }

    /// A lone ARW shows its largest embedded JPEG, which has no orientation
    /// of its own: a portrait frame must still come out upright, the same
    /// shape as its RAW decode (the viewer swaps one for the other in place).
    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"), arguments: ["DSC08866", "DSC04176", "DSC01697"])
    func aLoneARWsEmbeddedJPEGIsUpright(stem: String) throws {
        let url = Self.sample.appending(path: "\(stem).ARW")
        try #require(FileManager.default.fileExists(atPath: url.path), "\(stem).ARW isn't in sample/")
        let fs = LocalFileSystem()
        let header = try #require(try MetadataReader.header(url, using: fs))
        let lone = Photo(stem: stem, raw: PhotoFile(fingerprint: FileFingerprint(name: "\(stem).ARW", size: 0, modificationTimeNanos: 0), role: .raw))
        let embedded = try ImageLoader.load(lone, embeddedJPEGs: header.embeddedJPEGs, orientation: header.metadata.displayOrientation,
                                            in: Self.sample, using: fs, maxPixelSize: 1000)
        let raw = try ImageLoader.loadRAW(lone, in: Self.sample, using: fs, maxPixelSize: 1000)
        #expect((embedded.height > embedded.width) == (raw.height > raw.width), "\(stem): embedded \(embedded.width)×\(embedded.height), RAW \(raw.width)×\(raw.height)")
        // DSC08866 (A1 II) and DSC01697 (a6400) are portrait frames.
        #expect((embedded.height > embedded.width) == (stem != "DSC04176"))
    }

    @Test func theKindComesFromTheFileName() {
        #expect(RawDecoder.Kind(fileName: "DSC00001.ARW") == .arw)
        #expect(RawDecoder.Kind(fileName: "x.dng") == .dng)
        #expect(RawDecoder.Kind(fileName: "x.DNG") == .dng)
        #expect(RawDecoder.Kind(fileName: "") == .arw)
    }

    @Test func notARawFileFails() {
        #expect(throws: ImageDecoder.Failure.self) { try RawDecoder.decode(Data("not raw".utf8), maxPixelSize: 100) }
    }
}

struct RawSupportTests {
    @Test func knowsTheA1IIAndNotAnInventedBody() {
        #expect(RawDecoder.supports(cameraModel: "ILCE-1M2"))
        #expect(RawDecoder.supports(cameraModel: " ILCE-1M2 "))
        #expect(!RawDecoder.supports(cameraModel: "ILCE-99Z"))
        #expect(!RawDecoder.supports(cameraModel: "1M2"), "the whole model, not a suffix of it")
        #expect(RawDecoder.supports(cameraModel: nil), "unknown: try")
    }
}
