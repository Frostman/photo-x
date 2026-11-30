import CoreGraphics
import CoreImage
import Foundation

/// Full-resolution RAW decode through Core Image's `CIRAWFilter`.
///
/// On iOS, the Mac app's `RAWImageIODecoder` (CGImageSource with an empty
/// RAW dictionary) returns only the ARW's embedded 1616×1080 JPEG, measured
/// on the iPhone Duo in M2. `CIRAWFilter` is iOS's RAW engine; this renders
/// its output at scale 1.0 into an 8-bit sRGB CGImage, the same format the
/// shared canvas uploader produces, so the comparison stays like-for-like.
/// The filter applies EXIF orientation itself, so the result is orientation 1.
struct RAWCoreImageDecoder: ImageDecoder {
    /// One context for all decodes; intermediates aren't cached.
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Whether Core Image lists a Sony A1 II among supported cameras, plus
    /// how many Sony ILCE models it knows (for the report).
    static var a1IISupport: (listed: Bool, sonyModels: Int) {
        let models = CIRAWFilter.supportedCameraModels
        let sony = models.filter { $0.localizedCaseInsensitiveContains("ILCE") }
        return (sony.contains { $0.localizedCaseInsensitiveContains("ILCE-1M2") || $0.localizedCaseInsensitiveContains("ILCE-1 II") },
                sony.count)
    }

    func decode(url: URL) async throws -> DecodedImage {
        try await Task.detached(priority: .userInitiated) {
            try Self.decodeSync(url: url)
        }.value
    }

    private static func decodeSync(url: URL) throws -> DecodedImage {
        defer { context.clearCaches() }
        let start = CFAbsoluteTimeGetCurrent()
        guard let filter = CIRAWFilter(imageURL: url) else {
            throw DecodeError.sourceCreationFailed(url)
        }
        filter.scaleFactor = 1.0
        guard let output = filter.outputImage,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: srgb)
        else {
            throw DecodeError.imageCreationFailed(url)
        }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return DecodedImage(cgImage: cg, orientation: 1, decodeMS: ms,
                            colorSpaceName: "CIRAWFilter→\(cg.colorSpace?.name as String? ?? "?")")
    }
}
