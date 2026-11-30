import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decodes the entry's preview file (HIF / HEIF / HEIC / JPG / JPEG)
/// via ImageIO. Was `HEIFDecoder` historically; renamed once JPG
/// joined HIF as a peer preview format.
///
/// HEIF goes through `CGImageSourceCreateThumbnailAtIndex` at full size.
/// For an A1 II HIF that returns the same pixels as
/// `CGImageSourceCreateImageAtIndex`, but in one contiguous buffer that
/// reads ~3× faster than the tile-assembling image `ImageAtIndex` returns
/// (8640 px is wider than one HEVC frame), measured on an iPhone and a Mac.
/// JPG stays on `ImageAtIndex`: there the thumbnail call was slower and
/// not pixel-identical.
final class PreviewDecoder: ImageDecoder {
    /// Optional shared bytes cache. When present, the decoder serves
    /// repeat reads of the same preview file from RAM instead of
    /// re-touching the source media — the win for back-and-forth
    /// culling on SD/CFExpress where every disk seek matters. nil
    /// means "always read from disk" (used by tests + ad-hoc decoder
    /// construction).
    let bytesCache: PreviewBytesCache?

    init(bytesCache: PreviewBytesCache? = nil) {
        self.bytesCache = bytesCache
    }

    func decode(url: URL) async throws -> DecodedImage {
        let cache = self.bytesCache
        return try await Task.detached(priority: .userInitiated) {
            try await Self.run(url: url, bytesCache: cache)
        }.value
    }

    private static func run(url: URL, bytesCache: PreviewBytesCache?) async throws -> DecodedImage {
        let data: Data
        if let cache = bytesCache {
            if let cached = await cache.get(url.path) {
                #if DEBUG
                let usedMB = await cache.bytesUsed / (1024 * 1024)
                let count  = await cache.count
                Log.cache.notice("preview bytes HIT: \(url.lastPathComponent, privacy: .public) (\(cached.count, privacy: .public) B, cache \(count, privacy: .public) entries / \(usedMB, privacy: .public) MB)")
                #endif
                data = cached
            } else {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw DecodeError.fileNotFound(url)
                }
                let t0 = CFAbsoluteTimeGetCurrent()
                data = try Data(contentsOf: url)
                let readMS = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                await cache.set(data, for: url.path)
                #if DEBUG
                let usedMB = await cache.bytesUsed / (1024 * 1024)
                let count  = await cache.count
                Log.cache.notice("preview bytes MISS: \(url.lastPathComponent, privacy: .public) read \(data.count, privacy: .public) B in \(readMS, format: .fixed(precision: 1)) ms (cache \(count, privacy: .public) entries / \(usedMB, privacy: .public) MB)")
                #endif
            }
        } else {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw DecodeError.fileNotFound(url)
            }
            data = try Data(contentsOf: url)
        }
        return try decodeFromData(data, sourceURL: url)
    }

    private static func decodeFromData(_ data: Data, sourceURL: URL) throws -> DecodedImage {
        let start = CFAbsoluteTimeGetCurrent()

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldAllowFloat: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       sourceOptions as CFDictionary) else {
            throw DecodeError.sourceCreationFailed(sourceURL)
        }

        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldAllowFloat: true
        ]
        guard let rawCGImage = fullSizeHEIF(source, imageOptions)
                ?? CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary) else {
            throw DecodeError.imageCreationFailed(sourceURL)
        }

        // Read EXIF Orientation but do NOT pre-rotate the pixels — the
        // canvas renderer applies the rotation via shader texture-
        // coordinate transform, which is essentially free on the GPU
        // vs. ~1 s of CPU work to rotate 200 MB for an A1 II portrait.
        let orientation = OrientationApplier.readOrientation(from: source)

        let decodeMS = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let colorSpaceName = rawCGImage.colorSpace?.name as String? ?? "unknown"

        return DecodedImage(
            cgImage: rawCGImage,
            orientation: orientation,
            decodeMS: decodeMS,
            colorSpaceName: colorSpaceName
        )
    }

    /// A HEIF's primary image through the thumbnail API at full size, or nil
    /// (not HEIF, or the result isn't the full image) so the caller uses
    /// `ImageAtIndex`. Orientation stays unapplied: the canvas rotates.
    private static func fullSizeHEIF(_ source: CGImageSource, _ imageOptions: [CFString: Any]) -> CGImage? {
        guard let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              type.conforms(to: .heif) || type.conforms(to: .heic),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        var options = imageOptions
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        options[kCGImageSourceCreateThumbnailWithTransform] = false
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard image.width == width, image.height == height else {
            // The full decode is repeated by the caller: worth knowing.
            Log.decode.warning("full-size HEIF thumbnail came back \(image.width)x\(image.height), expected \(width)x\(height); decoding again")
            return nil
        }
        return image
    }
}
