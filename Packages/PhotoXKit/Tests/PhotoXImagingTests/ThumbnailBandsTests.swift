import CoreGraphics
import Foundation
import ImageIO
import PhotoXModel
import Testing
@testable import PhotoXImaging

struct ThumbnailBandsTests {
    /// A `w`×`h` thumbnail: a blue photo with black `rows` at the top and
    /// bottom and black `columns` at the sides (all others blue).
    static func thumbnail(_ w: Int, _ h: Int, rows: Int = 0, columns: Int = 0,
                          band: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.02, 0.02, 0.02)) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: band.r, green: band.g, blue: band.b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: columns, y: rows, width: w - 2 * columns, height: h - 2 * rows))
        return try #require(ctx.makeImage())
    }

    static let threeTwo = PixelSize(width: 8640, height: 5760)

    @Test func cropsTheBlackBandsOfA32PhotoIn43Thumbnail() throws {
        let image = try Self.thumbnail(160, 120, rows: 7)
        let out = ThumbnailBands.cropped(image, photoSize: Self.threeTwo)
        #expect(out.width == 160 && out.height == 106)
        // A photo recorded upright (portrait size) is turned the same way.
        let portrait = ThumbnailBands.cropped(image, photoSize: PixelSize(width: 5760, height: 8640))
        #expect(portrait.height == 106)
    }

    @Test func cropsSideBandsOfASquarePhoto() throws {
        let image = try Self.thumbnail(160, 120, columns: 20)
        let out = ThumbnailBands.cropped(image, photoSize: PixelSize(width: 5760, height: 5760))
        #expect(out.width == 120 && out.height == 120)
    }

    @Test func decodesAThumbnailOnceAndCropsTheDecodedImage() throws {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        // Full quality: a synthetic pure-blue edge bleeds into the band at
        // lower qualities (Sony's own thumbnails don't).
        CGImageDestinationAddImage(dest, try Self.thumbnail(160, 120, rows: 7, band: (0, 0, 0)),
                                   [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        let decoded = try #require(ThumbnailBands.decode(data as Data))
        #expect(decoded.width == 160 && decoded.height == 120)
        #expect(ThumbnailBands.cropped(decoded, photoSize: Self.threeTwo).height == 106)
        #expect(ThumbnailBands.decode(Data("not a jpeg".utf8)) == nil)
    }

    @Test func leavesAThumbnailThatFillsItsFrame() throws {
        // Bands expected from the shape, but the camera filled them with the photo.
        let filled = try Self.thumbnail(160, 120)
        #expect(ThumbnailBands.cropped(filled, photoSize: Self.threeTwo).height == 120)
        // Only one band dark (a dark sky, a bright foreground): not bands.
        let ctx = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 113, width: 160, height: 7)) // CG's origin is bottom left: the top rows
        let oneBand = try #require(ctx.makeImage())
        #expect(ThumbnailBands.cropped(oneBand, photoSize: Self.threeTwo).height == 120)
        // Grey bands aren't black.
        let grey = try Self.thumbnail(160, 120, rows: 7, band: (0.4, 0.4, 0.4))
        #expect(ThumbnailBands.cropped(grey, photoSize: Self.threeTwo).height == 120)
    }

    @Test func leavesItWhenTheShapesMatchOrTheSizeIsUnknown() throws {
        let image = try Self.thumbnail(160, 120, rows: 7)
        #expect(ThumbnailBands.cropped(image, photoSize: nil).height == 120)
        #expect(ThumbnailBands.cropped(image, photoSize: PixelSize(width: 4000, height: 3000)).height == 120)
        #expect(ThumbnailBands.cropped(image, photoSize: PixelSize(width: 0, height: 0)).height == 120)
    }

    @Test func removesOnlyTheBlackRowsTheCameraActuallyLeft() throws {
        // The camera made 6-row bands where the shape says 6⅔: 6 come off,
        // and the photo's first and last rows stay.
        let six = try Self.thumbnail(160, 120, rows: 6)
        #expect(ThumbnailBands.cropped(six, photoSize: Self.threeTwo).height == 108)
        // What's left is the photo's own shape (160×106 ≈ 3:2).
        let out = ThumbnailBands.cropped(try Self.thumbnail(160, 120, rows: 7), photoSize: Self.threeTwo)
        #expect(abs(Double(out.width) / Double(out.height) - 1.5) < 0.01)
    }

    @Test func aDarkPhotoEdgeNextToTheBandIsNeverCut() throws {
        // A 3:2 night shot: 7 band rows, then the photo's own top rows are
        // black too. The dark edge is wider than a band can be: left as is.
        let ctx = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 7, width: 160, height: 100)) // bottom: 7 black rows; top: 13
        let night = try #require(ctx.makeImage())
        #expect(ThumbnailBands.cropped(night, photoSize: Self.threeTwo).height == 120)
    }

    @Test func aBandNextToAVeryDarkPhotoEdgeIsMeasuredAgainstTheOtherBand() throws {
        // Like a real night shot: pure black bands (0), the photo's bottom
        // rows very dark (16/255) but not band black, the rest bright.
        let ctx = try #require(CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        ctx.setFillColor(CGColor(red: 16.0 / 255, green: 16.0 / 255, blue: 16.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 7, width: 160, height: 10)) // CG origin bottom left: photo rows 103–112
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 17, width: 160, height: 96))
        let out = ThumbnailBands.cropped(try #require(ctx.makeImage()), photoSize: Self.threeTwo)
        #expect(out.height == 106, "7 band rows off each side; the dark photo rows stay")
        let px = try #require(ThumbnailBands.rgba(out))
        let last = (out.height - 1) * out.width * 4
        #expect(px[last] > 8, "the last row kept is the dark photo row, not band")
    }

    @Test func bandSizesFollowThePhotosShape() throws {
        let threeTwo = try #require(ThumbnailBands.expectedBand(width: 160, height: 120, photoSize: Self.threeTwo))
        #expect(threeTwo.0 == .rows && abs(threeTwo.1 - 20.0 / 3) < 0.001)
        // 16:9: 90 rows of photo, 15 black above and below.
        let wide = try #require(ThumbnailBands.expectedBand(width: 160, height: 120, photoSize: PixelSize(width: 8640, height: 4860)))
        #expect(wide.0 == .rows && wide.1 == 15)
        let square = try #require(ThumbnailBands.expectedBand(width: 160, height: 120, photoSize: PixelSize(width: 5760, height: 5760)))
        #expect(square.0 == .columns && square.1 == 20)
        // Bands over a quarter of the frame aren't bands.
        #expect(ThumbnailBands.expectedBand(width: 160, height: 120, photoSize: PixelSize(width: 4000, height: 1000)) == nil)
    }
}
