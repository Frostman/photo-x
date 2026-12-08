import CoreGraphics
import Foundation
import ImageIO
import PhotoXModel

/// Cameras store a fixed-size embedded thumbnail (Sony: 160×120, 4:3) and
/// fit photos of other shapes into it with black bands: a 3:2 photo gets 7
/// black rows at the top and bottom, a 1:1 photo black columns at the
/// sides. This removes exactly those black rows or columns and nothing
/// else: no pixel of the photo is cut, and what's left keeps the photo's
/// own proportions.
///
/// The photo's shape says which edges can have bands and how wide they can
/// be; the pixels say how wide they are. A band is only removed when both
/// edges have one of the expected width, every pixel in it near black.
/// Where the photo's own edge is very dark too, that side is measured
/// against the other band's black; if both edges are that dark (a night
/// sky top and bottom), the thumbnail is left as it is rather than risk
/// cutting the photo.
public enum ThumbnailBands {
    /// Brightest channel value a band pixel may have (JPEG noise on black).
    static let darkLimit: UInt8 = 40

    /// Decodes an embedded thumbnail at once (not lazily), so `cropped`
    /// reading its pixels and the grid drawing the result share one decode.
    public static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    enum Axis: Equatable {
        /// Bands at the top and bottom.
        case rows
        /// Bands at the left and right.
        case columns
    }

    /// The thumbnail without its black bands, or `image` itself when it has
    /// none (or `photoSize` is unknown).
    public static func cropped(_ image: CGImage, photoSize: PixelSize?) -> CGImage {
        let w = image.width, h = image.height
        guard let (axis, band) = expectedBand(width: w, height: h, photoSize: photoSize),
              let pixels = rgba(image) else { return image }
        // A band may be a little narrower than the shape says (the camera
        // rounded the other way), never wider: a wider dark edge is the photo.
        let widest = Int(band.rounded(.up))
        let allowed = max(1, Int(band.rounded(.down)) - 1) ... widest
        let lines = axis == .rows ? h : w
        /// Brightest channel value in one row or column.
        func brightest(_ line: Int) -> UInt8 {
            var m: UInt8 = 0
            for i in 0 ..< (axis == .rows ? w : h) {
                let (x, y) = axis == .rows ? (i, line) : (line, i)
                let p = (y * w + x) * 4
                m = max(m, pixels[p], pixels[p + 1], pixels[p + 2])
            }
            return m
        }
        /// Black lines in from one edge (`step` 1: top or left; -1: bottom
        /// or right), counted up to one past the widest band.
        func blackLines(from start: Int, step: Int, limit: UInt8) -> Int {
            (0 ... widest).first { brightest(start + step * $0) > limit } ?? widest + 1
        }
        var lead = blackLines(from: 0, step: 1, limit: darkLimit)
        var trail = blackLines(from: lines - 1, step: -1, limit: darkLimit)
        // A very dark photo edge can run on from one band. If the other band
        // is clean, measure again against that band's own black (JPEG noise
        // on a band stays far below a dark photo's pixels).
        if allowed.contains(lead) != allowed.contains(trail) {
            let clean = allowed.contains(lead) ? (0 ..< lead) : (lines - trail ..< lines)
            let black = clean.map(brightest).max() ?? darkLimit
            let tight = black < darkLimit - 4 ? black + 4 : darkLimit
            if allowed.contains(lead) {
                trail = blackLines(from: lines - 1, step: -1, limit: tight)
            } else {
                lead = blackLines(from: 0, step: 1, limit: tight)
            }
        }
        guard allowed.contains(lead), allowed.contains(trail) else { return image }
        let rect = axis == .rows
            ? CGRect(x: 0, y: lead, width: w, height: h - lead - trail)
            : CGRect(x: lead, y: 0, width: w - lead - trail, height: h)
        return image.cropping(to: rect) ?? image
    }

    /// Which edges of a `width`×`height` thumbnail a photo of `photoSize`'s
    /// shape leaves black, and how many rows or columns each band would be
    /// (fractional); nil when the shapes match. The photo's size is turned
    /// to the thumbnail's orientation: both are stored the way the sensor
    /// reads, before any rotation.
    static func expectedBand(width w: Int, height h: Int, photoSize: PixelSize?) -> (Axis, Double)? {
        guard let size = photoSize, size.width > 0, size.height > 0, w > 0, h > 0 else { return nil }
        let long = Double(max(size.width, size.height)), short = Double(min(size.width, size.height))
        let photo = w >= h ? long / short : short / long
        let thumb = Double(w) / Double(h)
        guard abs(photo - thumb) / thumb > 0.02 else { return nil }
        let (axis, band, across) = photo > thumb
            ? (Axis.rows, (Double(h) - Double(w) / photo) / 2, h)
            : (Axis.columns, (Double(w) - Double(h) * photo) / 2, w)
        // Bands over a quarter of the frame aren't a thumbnail's bands.
        guard band >= 1, band * 4 < Double(across) else { return nil }
        return (axis, band)
    }

    /// The image as RGBA bytes, top row first.
    static func rgba(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? pixels : nil
    }
}
