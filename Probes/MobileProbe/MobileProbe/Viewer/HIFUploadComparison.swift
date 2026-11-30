import CoreGraphics
import Foundation
import ImageIO
import Metal

/// HIF step 2: which way of getting a HIF onto the GPU is cheapest, and do
/// they all give the same pixels? Measurement only; nothing here feeds the
/// viewer, and the shared texture cache is untouched.
///
/// The file is read once; every path decodes from those bytes, twice (the
/// first pass is kept as `coldMs`, the second is reported). Paths:
/// - `current`: the shared `PreviewDecoder`'s options (float allowed), then
///   the shared canvas uploader's CPU redraw into 8-bit BGRA.
/// - `native10bit`: the same decoded image uploaded as is into a 10-bit
///   `bgr10a2Unorm` texture (only if the layout is packed 10-bit). No CPU
///   conversion; the display shader would have to apply the sRGB curve.
/// - `noFloat`, `sdr`, `thumbnailAPI`: decoder options that may hand back
///   8-bit pixels, each followed by the canvas uploader's redraw.
///
/// Colour check: each path's pixels, as they would reach the texture, are
/// compared with `current`'s on a fixed 64×64 sample grid, in 8-bit levels.
enum HIFUploadComparison {
    struct Row: Codable, Sendable {
        var layout: String?
        var decodeMs: Double?
        var uploadMs: Double?
        var coldMs: Double?
        /// Largest difference from `current` on the sample grid, in 8-bit levels.
        var maxDiff: Int?
        var error: String?
    }

    struct Result: Codable, Sendable {
        var pixels: String?
        var current: Row?
        var native10bit: Row?
        var noFloat: Row?
        var sdr: Row?
        var thumbnailAPI: Row?
        /// Simulator only: textures cropped to the GPU's size limit.
        var croppedForGPULimit = false
    }

    private enum Decode: CaseIterable {
        case current, noFloat, sdr, thumbnailAPI
    }

    /// Runs every path on `url`. `maxSide` is the GPU's texture limit.
    static func run(url: URL, maxSide: Int, cancelled: () -> Bool) -> Result {
        var result = Result()
        guard let data = try? Data(contentsOf: url) else {
            result.current = Row(error: "read failed")
            return result
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            result.current = Row(error: "no Metal")
            return result
        }
        var reference: [UInt8]?   // `current`'s sample grid, BGR 8-bit

        for decode in Decode.allCases {
            if cancelled() { break }
            var row = Row()
            var nativeRow = Row()
            for pass in 0 ..< 2 {
                let t0 = CFAbsoluteTimeGetCurrent()
                guard let image = decodeImage(data, decode) else {
                    row.error = "decode failed"
                    break
                }
                let decodeMs = ms(since: t0)
                let w = image.width, h = image.height
                let tw = min(w, maxSide), th = min(h, maxSide)
                if tw != w || th != h { result.croppedForGPULimit = true }
                result.pixels = "\(w)x\(h)"

                // The canvas uploader's path: redraw into 8-bit BGRA, then upload.
                let t1 = CFAbsoluteTimeGetCurrent()
                let bitmap = bitmap8bit(image)
                let uploaded = bitmap.flatMap { upload8bit($0, w: w, tw: tw, th: th, device: device, queue: queue) } ?? false
                let uploadMs = ms(since: t1)

                if pass == 0 {
                    row.coldMs = round2(decodeMs + uploadMs)
                } else {
                    row.layout = ViewerSession.describeLayout(image)
                    row.decodeMs = round2(decodeMs)
                    row.uploadMs = uploaded ? round2(uploadMs) : nil
                    if !uploaded { row.error = "upload failed" }
                    if let bitmap {
                        let grid = sampleBGRA8(bitmap, w: w, h: h)
                        if decode == .current { reference = grid }
                        row.maxDiff = reference.map { maxDifference($0, grid) }
                    }
                }

                // 10-bit as is: only from the current decode, only for packed 10-bit.
                if decode == .current {
                    guard isPacked10bit(image) else {
                        nativeRow.error = "decoded layout isn't packed 10-bit"
                        continue
                    }
                    let t2 = CFAbsoluteTimeGetCurrent()
                    let ok = upload10bit(image, tw: tw, th: th, device: device, queue: queue)
                    let nativeMs = ms(since: t2)
                    if pass == 0 {
                        nativeRow.coldMs = round2(decodeMs + nativeMs)
                    } else {
                        nativeRow.layout = ViewerSession.describeLayout(image) + " → bgr10a2Unorm"
                        nativeRow.decodeMs = round2(decodeMs)
                        nativeRow.uploadMs = ok ? round2(nativeMs) : nil
                        if !ok { nativeRow.error = "upload failed" }
                        if let grid = sample10bit(image), let reference {
                            nativeRow.maxDiff = maxDifference(reference, grid)
                        }
                    }
                }
            }
            switch decode {
            case .current:
                result.current = row
                result.native10bit = nativeRow
            case .noFloat: result.noFloat = row
            case .sdr: result.sdr = row
            case .thumbnailAPI: result.thumbnailAPI = row
            }
        }
        return result
    }

    // MARK: - Decoding

    private static func decodeImage(_ data: Data, _ decode: Decode) -> CGImage? {
        let allowFloat = decode == .current
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: true,
                                              kCGImageSourceShouldAllowFloat: allowFloat]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
        var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceShouldAllowFloat: allowFloat]
        switch decode {
        case .current, .noFloat:
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        case .sdr:
            options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        case .thumbnailAPI:
            // Full size through the thumbnail API, which usually returns 8-bit.
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
            options[kCGImageSourceCreateThumbnailWithTransform] = false
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    // MARK: - Uploads (same texture setup as the shared cache: shared storage, mipmapped)

    /// What `MTLTextureCache.uploadTexture` does: CGContext redraw into 8-bit
    /// BGRA sRGB (passed in), copy into a texture, generate mipmaps.
    private static func upload8bit(_ bitmap: Data, w: Int, tw: Int, th: Int,
                                   device: MTLDevice, queue: MTLCommandQueue) -> Bool {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: tw, height: th, mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return false }
        bitmap.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0,
                                           withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        return mipmapAndWait(t, queue)
    }

    /// The decoded packed 10-bit words, copied as they are into `bgr10a2Unorm`
    /// (B in bits 0–9, G 10–19, R 20–29, the 2 unused bits as alpha).
    private static func upload10bit(_ image: CGImage, tw: Int, th: Int,
                                    device: MTLDevice, queue: MTLCommandQueue) -> Bool {
        guard let data = image.dataProvider?.data else { return false }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgr10a2Unorm, width: tw, height: th, mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let base = CFDataGetBytePtr(data) else { return false }
        t.replace(region: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0, withBytes: base, bytesPerRow: image.bytesPerRow)
        return mipmapAndWait(t, queue)
    }

    private static func mipmapAndWait(_ t: MTLTexture, _ queue: MTLCommandQueue) -> Bool {
        guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return false }
        blit.generateMipmaps(for: t)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed
    }

    /// The canvas uploader's redraw: 8-bit BGRA, premultiplied first, little endian, sRGB.
    private static func bitmap8bit(_ image: CGImage) -> Data? {
        let w = image.width, h = image.height
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue),
              let base = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Data(bytes: base, count: w * h * 4)
    }

    static func isPacked10bit(_ image: CGImage) -> Bool {
        image.bitsPerComponent == 10 && image.bitsPerPixel == 32
            && image.alphaInfo == .noneSkipFirst && image.byteOrderInfo == .order32Little
            && !image.bitmapInfo.contains(.floatComponents)
    }

    // MARK: - Colour check

    private static let grid = 64

    /// B, G, R at a 64×64 grid of points, from an 8-bit BGRA buffer.
    private static func sampleBGRA8(_ bitmap: Data, w: Int, h: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(grid * grid * 3)
        bitmap.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for gy in 0 ..< grid {
                for gx in 0 ..< grid {
                    let x = (gx * 2 + 1) * w / (grid * 2), y = (gy * 2 + 1) * h / (grid * 2)
                    let i = (y * w + x) * 4
                    out += [p[i], p[i + 1], p[i + 2]]
                }
            }
        }
        return out
    }

    /// The same points from the packed 10-bit words, scaled to 8-bit levels.
    private static func sample10bit(_ image: CGImage) -> [UInt8]? {
        guard let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data) else { return nil }
        let w = image.width, h = image.height, bpr = image.bytesPerRow
        var out: [UInt8] = []
        out.reserveCapacity(grid * grid * 3)
        func level(_ v: UInt32) -> UInt8 { UInt8((Double(v) * 255 / 1023).rounded()) }
        for gy in 0 ..< grid {
            for gx in 0 ..< grid {
                let x = (gx * 2 + 1) * w / (grid * 2), y = (gy * 2 + 1) * h / (grid * 2)
                let o = y * bpr + x * 4
                let word = UInt32(base[o]) | UInt32(base[o + 1]) << 8 | UInt32(base[o + 2]) << 16 | UInt32(base[o + 3]) << 24
                out += [level(word & 0x3FF), level(word >> 10 & 0x3FF), level(word >> 20 & 0x3FF)]
            }
        }
        return out
    }

    private static func maxDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return 255 }
        return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    private static func ms(since t: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - t) * 1000 }
    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
