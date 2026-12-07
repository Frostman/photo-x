import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotoXImaging

struct ImageDecoderTests {
    /// A JPEG of `w`×`h` with EXIF orientation `orientation`, made in memory.
    static func jpeg(width w: Int, height h: Int, orientation: Int = 1) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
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
