import CoreGraphics
import PhotoXImaging
import Testing

struct HistogramTests {
    /// Left half pure red, right half mid grey, sRGB.
    private func image(width: Int = 200, height: Int = 100) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        ctx.setFillColor(CGColor(srgbRed: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func countsEachChannelSeparately() throws {
        let h = RGBHistogram(try image())
        #expect(h.pixels == 200 * 100)
        #expect(h.red.count == 256 && h.green.count == 256 && h.blue.count == 256)
        #expect(h.red[255] == 10_000)
        #expect(h.red[128] == 10_000)
        #expect(h.green[0] == 10_000 && h.green[128] == 10_000)
        #expect(h.blue[0] == 10_000 && h.blue[128] == 10_000)
        #expect(h.red.reduce(0, +) == h.pixels)
        #expect(h.scaleMax == 9_800)
    }

    @Test func samplesBigImagesAtAFixedWidth() throws {
        let h = RGBHistogram(try image(width: 4000, height: 2000), sampleWidth: 1024)
        #expect(h.pixels == 1024 * 512)
        #expect(h.green.reduce(0, +) == h.pixels)
    }
}
