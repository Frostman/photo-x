import CoreGraphics
import Foundation
import ImageIO
import PhotoXModel

/// Decodes HIF/HEIF/JPG bytes with ImageIO, turned upright.
public enum ImageDecoder {
    public struct Failure: Error, Sendable, Equatable, CustomStringConvertible {
        public let reason: String
        public var description: String { reason }
    }

    /// The image, upright, no larger than `maxPixelSize` on its long side
    /// (nil: full size). Large images are decoded straight at the smaller
    /// size, never full size first.
    public static func decode(_ data: Data, maxPixelSize: Int? = nil) throws(Failure) -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw Failure(reason: "not an image ImageIO can read")
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let maxPixelSize {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize
        } else if let size = pixelSize(source) {
            options[kCGImageSourceThumbnailMaxPixelSize] = max(size.width, size.height)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure(reason: "ImageIO couldn't decode it")
        }
        return image
    }

    /// Stored pixel size (before orientation).
    public static func pixelSize(_ data: Data) -> PixelSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return pixelSize(source)
    }

    private static func pixelSize(_ source: CGImageSource) -> PixelSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return PixelSize(width: w, height: h)
    }
}

/// Decoded images for the viewer: the current photo plus one on each side,
/// at screen size; a full-size decode only for the photo being zoomed.
/// Bounded: older entries are dropped first.
public final class ImageCache: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        public var photoID: String
        public var fullSize: Bool
        /// Decoded from the ARW rather than the HIF/JPG (or embedded JPEG).
        public var raw: Bool
        public init(photoID: String, fullSize: Bool, raw: Bool = false) {
            self.photoID = photoID
            self.fullSize = fullSize
            self.raw = raw
        }
    }

    private let lock = NSLock()
    private var entries: [(Key, CGImage)] = []
    private let limitBytes: Int

    /// `limitBytes`: the most decoded pixels kept (4 bytes a pixel).
    public init(limitBytes: Int) { self.limitBytes = limitBytes }

    public func image(_ key: Key) -> CGImage? {
        lock.withLock { entries.first { $0.0 == key }?.1 }
    }

    public func insert(_ image: CGImage, for key: Key) {
        lock.withLock {
            entries.removeAll { $0.0 == key }
            entries.append((key, image))
            while entries.count > 1, entries.reduce(0, { $0 + Self.bytes($1.1) }) > limitBytes {
                entries.removeFirst()
            }
        }
    }

    /// Keeps only `keys` (call on navigation).
    public func retain(only keys: Set<Key>) {
        lock.withLock { entries.removeAll { !keys.contains($0.0) } }
    }

    public func removeAll() { lock.withLock { entries.removeAll() } }

    public var bytes: Int { lock.withLock { entries.reduce(0) { $0 + Self.bytes($1.1) } } }

    static func bytes(_ image: CGImage) -> Int { image.bytesPerRow * image.height }
}
