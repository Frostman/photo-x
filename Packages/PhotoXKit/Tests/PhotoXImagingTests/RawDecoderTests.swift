import CoreGraphics
import Foundation
import PhotoXFiles
import PhotoXImaging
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
