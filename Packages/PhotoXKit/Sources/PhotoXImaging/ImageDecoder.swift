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
    /// size, never full size first. `orientation` turns an image that has
    /// no orientation of its own (an ARW's embedded JPEG); an image's own
    /// tag always wins.
    public static func decode(_ data: Data, maxPixelSize: Int? = nil, orientation: Orientation = .up) throws(Failure) -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw Failure(reason: "not an image ImageIO can read")
        }
        let image = try upright(source, maxPixelSize: maxPixelSize)
        guard orientation != .up, ownOrientation(source) == nil else { return image }
        guard let turned = oriented(image, orientation) else { throw Failure(reason: "no memory to turn the image upright") }
        return turned
    }

    private static func upright(_ source: CGImageSource, maxPixelSize: Int?) throws(Failure) -> CGImage {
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

    /// The EXIF orientation the image carries, nil when it has none.
    private static func ownOrientation(_ source: CGImageSource) -> Int? {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return props?[kCGImagePropertyOrientation] as? Int
    }

    /// `image` (stored pixels) turned upright as EXIF `orientation` says,
    /// redrawn into its own pixels.
    static func oriented(_ image: CGImage, _ orientation: Orientation) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let sideways = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        let out = sideways ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        // Core Graphics space (origin bottom left).
        var t = CGAffineTransform.identity
        switch orientation {
        case .down, .downMirrored: t = t.translatedBy(x: out.width, y: out.height).rotated(by: .pi)
        case .left, .leftMirrored: t = t.translatedBy(x: out.width, y: 0).rotated(by: .pi / 2)
        case .right, .rightMirrored: t = t.translatedBy(x: 0, y: out.height).rotated(by: -.pi / 2)
        case .up, .upMirrored: break
        }
        switch orientation {
        case .upMirrored, .downMirrored, .leftMirrored, .rightMirrored: t = t.translatedBy(x: w, y: 0).scaledBy(x: -1, y: 1)
        default: break
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        // The image's own space, else sRGB (a space a context can't use).
        let spaces = [image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }, sRGB].compactMap { $0 }
        guard let ctx = spaces.lazy.compactMap({
            CGContext(data: nil, width: Int(out.width), height: Int(out.height), bitsPerComponent: 8,
                      bytesPerRow: 0, space: $0, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }).first else { return nil }
        ctx.concatenate(t)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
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
    private var limitBytes: Int

    /// `limitBytes`: the most decoded pixels kept (4 bytes a pixel).
    public init(limitBytes: Int) { self.limitBytes = limitBytes }

    /// A new limit (the screen grew); applies from the next insert.
    public func setLimit(_ bytes: Int) { lock.withLock { limitBytes = bytes } }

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
