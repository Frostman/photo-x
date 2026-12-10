import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotoXImaging
import PhotoXModel

struct ImageDecoderTests {
    /// A JPEG of `w`×`h` with EXIF orientation `orientation` (nil: no
    /// orientation tag at all, like an ARW's embedded JPEG), made in memory.
    /// `quadrants`: red, green, blue and white quarters (stored top left,
    /// top right, bottom left, bottom right), so every turn looks different.
    static func jpeg(width w: Int, height h: Int, orientation: Int? = 1, quadrants: Bool = false) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if quadrants {
            // Core Graphics space: y counts up from the bottom.
            let (hw, hh) = (CGFloat(w) / 2, CGFloat(h) / 2)
            ctx.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: hw, y: hh, width: hw, height: hh))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: hw, height: hh))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: hw, y: 0, width: hw, height: hh))
        }
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1.0]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// The colour at the middle of each quarter of `image`, as it would
    /// show (top left, top right, bottom left, bottom right), each channel
    /// rounded to 0 or 1.
    static func quadrants(_ image: CGImage) throws -> [String] {
        let (w, h) = (image.width, image.height)
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        // Bitmap memory: row 0 is the top.
        return [(w / 4, h / 4), (3 * w / 4, h / 4), (w / 4, 3 * h / 4), (3 * w / 4, 3 * h / 4)].map { x, y in
            let p = pixels + y * w * 4 + x * 4
            return (0 ..< 3).map { p[$0] > 127 ? "1" : "0" }.joined()
        }
    }

    @Test func decodesFullSizeAndDownsampled() throws {
        let data = try Self.jpeg(width: 600, height: 400)
        let full = try ImageDecoder.decode(data)
        #expect(full.width == 600 && full.height == 400)
        let small = try ImageDecoder.decode(data, maxPixelSize: 150)
        #expect(small.width == 150 && small.height == 100)
        #expect(ImageDecoder.pixelSize(data)?.width == 600)
    }

    @Test func turnsImagesUpright() throws {
        let data = try Self.jpeg(width: 600, height: 400, orientation: 8)
        let image = try ImageDecoder.decode(data, maxPixelSize: 300)
        #expect(image.width == 200 && image.height == 300)
    }

    /// An ARW's embedded JPEG has no orientation: the photo's is applied,
    /// exactly as ImageIO applies a tag (all eight, mirrored ones too).
    @Test(arguments: Orientation.allCases)
    func turnsUntaggedImagesAsTheirPhotoSays(orientation: Orientation) throws {
        let tagged = try ImageDecoder.decode(try Self.jpeg(width: 60, height: 40, orientation: orientation.rawValue, quadrants: true))
        let untagged = try ImageDecoder.decode(try Self.jpeg(width: 60, height: 40, orientation: nil, quadrants: true),
                                               orientation: orientation)
        #expect(untagged.width == tagged.width && untagged.height == tagged.height)
        #expect(try Self.quadrants(untagged) == Self.quadrants(tagged))
        // Downsampled too.
        let small = try ImageDecoder.decode(try Self.jpeg(width: 600, height: 400, orientation: nil), maxPixelSize: 300,
                                            orientation: orientation)
        #expect(max(small.width, small.height) == 300)
    }

    @Test func anImagesOwnOrientationWins() throws {
        // Tagged upright (1): the photo's orientation isn't applied on top.
        let image = try ImageDecoder.decode(try Self.jpeg(width: 600, height: 400, orientation: 1), orientation: .left)
        #expect(image.width == 600 && image.height == 400)
        let turned = try ImageDecoder.decode(try Self.jpeg(width: 600, height: 400, orientation: 8), orientation: .right)
        #expect(turned.width == 400 && turned.height == 600)
    }

    @Test func rejectsNonImages() {
        #expect(throws: ImageDecoder.Failure.self) { try ImageDecoder.decode(Data("nope".utf8)) }
    }

    @Test func cacheStaysWithinItsLimit() throws {
        let image = try ImageDecoder.decode(try Self.jpeg(width: 100, height: 100))
        let one = image.bytesPerRow * image.height
        let cache = ImageCache(limitBytes: one * 2)
        for i in 0 ..< 5 { cache.insert(image, for: .init(photoID: "\(i)", fullSize: false)) }
        #expect(cache.bytes <= one * 2)
        #expect(cache.image(.init(photoID: "4", fullSize: false)) != nil)
        #expect(cache.image(.init(photoID: "0", fullSize: false)) == nil)
        cache.retain(only: [.init(photoID: "4", fullSize: false)])
        #expect(cache.image(.init(photoID: "3", fullSize: false)) == nil)
    }
}
