import CoreGraphics

/// Red, green and blue histograms of a photo, 256 levels each, sRGB-encoded,
/// as the Mac app's sidebar shows them.
public struct RGBHistogram: Hashable, Sendable {
    public var red: [Int]
    public var green: [Int]
    public var blue: [Int]
    public var pixels: Int

    public static let empty = RGBHistogram(red: [], green: [], blue: [], pixels: 0)

    public init(red: [Int], green: [Int], blue: [Int], pixels: Int) {
        self.red = red
        self.green = green
        self.blue = blue
        self.pixels = pixels
    }

    /// From a copy at most `sampleWidth` pixels wide (cost stays about the
    /// same whatever the photo's size).
    public init(_ image: CGImage, sampleWidth: Int = 1024) {
        let w = min(sampleWidth, image.width)
        let h = max(1, Int((Double(w) * Double(image.height) / Double(max(image.width, 1))).rounded()))
        guard w > 0, image.height > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
            self = .empty
            return
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var red = [Int](repeating: 0, count: 256)
        var green = red, blue = red
        let rowBytes = ctx.bytesPerRow
        for y in 0 ..< h {
            let row = data + y * rowBytes
            for x in 0 ..< w {
                red[Int(row[x * 4])] += 1
                green[Int(row[x * 4 + 1])] += 1
                blue[Int(row[x * 4 + 2])] += 1
            }
        }
        self.init(red: red, green: green, blue: blue, pixels: w * h)
    }

    /// The height the tallest bins are drawn to: just under the tallest
    /// channel's peak, so one spike (a clear sky) doesn't flatten the rest.
    public var scaleMax: Int {
        max(1, Int(Double(max(red.max() ?? 0, green.max() ?? 0, blue.max() ?? 0)) * 0.98))
    }
}
