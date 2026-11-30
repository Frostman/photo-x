import CoreGraphics
import Foundation
import ImageIO
import Metal

/// Which way of getting a HIF or JPG onto the GPU is cheapest, and do they
/// all give the same pixels? Measurement only; nothing here feeds the
/// viewer, and the shared texture cache is untouched.
///
/// The file is read once; every path decodes from those bytes. Round 0 runs
/// every path once in a fixed order (kept as `firstMs`); rounds 1–3 run them
/// again, each round in a rotated order, and the median is reported.
///
/// Decodes:
/// - `imageAtIndex`: the shared `PreviewDecoder`'s call and options.
/// - `thumbnailAPI`: `CGImageSourceCreateThumbnailAtIndex` at full size. On
///   HIF it returns an image backed by one contiguous surface, which reads
///   much faster than `imageAtIndex`'s tile-assembling provider.
///
/// Uploads (shared storage, like the shared cache, unless noted):
/// - `redraw8`: the shared canvas uploader: CGContext redraw into 8-bit
///   BGRA sRGB, copy into `bgra8Unorm_srgb`, optionally generate mipmaps.
/// - `asIs`: the decoded bytes copied unchanged into the matching Metal
///   format (`bgr10a2Unorm` for packed 10-bit, `rgba8Unorm_srgb` /
///   `bgra8Unorm_srgb` for 8-bit). sRGB images only.
/// - `asIsGPUCopy`: the decoded bytes into a Metal buffer, then a GPU blit
///   into a private texture, with mipmaps.
///
/// The shared canvas samples only mip level 0 today (its sampler has no
/// `mip_filter`), so the "no mipmaps" rows show what that unused work costs.
///
/// Colour check: each path's pixels, as they would reach the texture, are
/// compared with `current`'s on a fixed 64×64 grid, in 8-bit levels.
enum UploadComparison {
    struct Row: Codable, Sendable {
        var name: String
        var layout: String?
        /// Medians of the timed rounds.
        var decodeMs: Double?
        var uploadMs: Double?
        var totalMs: Double?
        /// Decode + upload in round 0.
        var firstMs: Double?
        /// Largest footprint growth while the decoded image and texture were alive.
        var peakDeltaMB: Int?
        /// Largest difference from `current` on the sample grid, in 8-bit levels.
        var maxDiff: Int?
        var error: String?
    }

    struct Result: Codable, Sendable {
        /// "HIF", "JPG", …
        var format: String?
        var pixels: String?
        var rounds = 0
        var rows: [Row] = []
        /// Simulator only: textures cropped to the GPU's size limit.
        var croppedForGPULimit = false
    }

    private enum Decode { case imageAtIndex, thumbnailAPI }
    private enum Upload { case redraw8(mipmaps: Bool), asIs(mipmaps: Bool), asIsGPUCopy }
    private struct Path {
        let name: String
        let decode: Decode
        let upload: Upload
    }

    private static let paths: [Path] = [
        Path(name: "current", decode: .imageAtIndex, upload: .redraw8(mipmaps: true)),
        Path(name: "current · as is", decode: .imageAtIndex, upload: .asIs(mipmaps: true)),
        Path(name: "thumbnail API", decode: .thumbnailAPI, upload: .redraw8(mipmaps: true)),
        Path(name: "thumbnail API · as is", decode: .thumbnailAPI, upload: .asIs(mipmaps: true)),
        Path(name: "thumbnail API · as is · GPU copy", decode: .thumbnailAPI, upload: .asIsGPUCopy),
        Path(name: "thumbnail API · no mipmaps", decode: .thumbnailAPI, upload: .redraw8(mipmaps: false)),
        Path(name: "thumbnail API · as is · no mipmaps", decode: .thumbnailAPI, upload: .asIs(mipmaps: false)),
    ]
    static let timedRounds = 3

    /// Runs every path on `url`. `maxSide` is the GPU's texture limit.
    static func run(url: URL, maxSide: Int, cancelled: () -> Bool) -> Result {
        var result = Result(format: url.pathExtension.uppercased())
        guard let data = try? Data(contentsOf: url) else {
            result.rows = [Row(name: "current", error: "read failed")]
            return result
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            result.rows = [Row(name: "current", error: "no Metal")]
            return result
        }
        var rows = paths.map { Row(name: $0.name) }
        var decodeTimes = Array(repeating: [Double](), count: paths.count)
        var uploadTimes = Array(repeating: [Double](), count: paths.count)
        var reference: [UInt8]?   // `current`'s sample grid, BGR 8-bit

        roundLoop: for round in 0 ... timedRounds {
            // Round 0 in list order (so `current` sets the colour reference
            // first); later rounds rotated so no path always runs first.
            let order = paths.indices.map { (($0 + max(round - 1, 0) * 2) % paths.count) }
            for i in order {
                if cancelled() { break roundLoop }
                if rows[i].error != nil { continue }
                let path = paths[i]
                autoreleasepool {
                    let before = MemoryInfo.footprintMB
                    let t0 = CFAbsoluteTimeGetCurrent()
                    guard let image = decodeImage(data, path.decode) else {
                        rows[i].error = "decode failed"
                        return
                    }
                    let decodeMs = ms(since: t0)
                    let w = image.width, h = image.height
                    let tw = min(w, maxSide), th = min(h, maxSide)
                    if tw != w || th != h { result.croppedForGPULimit = true }
                    result.pixels = "\(w)x\(h)"

                    let t1 = CFAbsoluteTimeGetCurrent()
                    var grid: [UInt8]?
                    let texture: MTLTexture?
                    var target: AsIs?
                    switch path.upload {
                    case .redraw8(let mipmaps):
                        let bitmap = bitmap8bit(image)
                        texture = bitmap.flatMap { upload($0, bytesPerRow: w * 4, as: AsIs(format: .bgra8Unorm_srgb), tw: tw, th: th,
                                                          mipmaps: mipmaps, device: device, queue: queue) }
                        if round == 0, let bitmap { grid = sample(bitmap, w: w, h: h, bytesPerRow: w * 4, layout: .bgra8) }
                    case .asIs(let mipmaps):
                        target = asIs(image)
                        if let target, let pixels = image.dataProvider?.data as Data? {
                            texture = upload(pixels, bytesPerRow: image.bytesPerRow, as: target, tw: tw, th: th,
                                             mipmaps: mipmaps, device: device, queue: queue)
                            if round == 0 { grid = sample(pixels, w: w, h: h, bytesPerRow: image.bytesPerRow, layout: layout(of: target)) }
                        } else {
                            texture = nil
                        }
                    case .asIsGPUCopy:
                        target = asIs(image)
                        if let target, let pixels = image.dataProvider?.data as Data? {
                            texture = gpuCopy(pixels, bytesPerRow: image.bytesPerRow, as: target, tw: tw, th: th,
                                              device: device, queue: queue)
                            if round == 0 { grid = sample(pixels, w: w, h: h, bytesPerRow: image.bytesPerRow, layout: layout(of: target)) }
                        } else {
                            texture = nil
                        }
                    }
                    let uploadMs = ms(since: t1)
                    let delta = MemoryInfo.footprintMB - before
                    rows[i].peakDeltaMB = max(rows[i].peakDeltaMB ?? delta, delta)

                    guard texture != nil else {
                        rows[i].error = target == nil && !isRedraw(path.upload)
                            ? "layout can't go up as is: \(ViewerSession.describeLayout(image))"
                            : "upload failed"
                        return
                    }
                    if round == 0 {
                        rows[i].firstMs = round2(decodeMs + uploadMs)
                        rows[i].layout = ViewerSession.describeLayout(image) + (target.map { " → \($0.name)" } ?? "")
                        if let grid {
                            if path.decode == .imageAtIndex, isRedraw(path.upload) { reference = grid }
                            rows[i].maxDiff = reference.map { maxDifference($0, grid) }
                        }
                    } else {
                        decodeTimes[i].append(decodeMs)
                        uploadTimes[i].append(uploadMs)
                    }
                }
            }
            result.rounds = round
        }
        for i in rows.indices {
            guard let d = median(decodeTimes[i]), let u = median(uploadTimes[i]) else { continue }
            rows[i].decodeMs = round2(d)
            rows[i].uploadMs = round2(u)
            rows[i].totalMs = median(zip(decodeTimes[i], uploadTimes[i]).map { $0 + $1 }).map(round2)
        }
        result.rows = rows
        return result
    }

    // MARK: - Decoding

    private static func decodeImage(_ data: Data, _ decode: Decode) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: true, kCGImageSourceShouldAllowFloat: true]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else { return nil }
        var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true, kCGImageSourceShouldAllowFloat: true]
        switch decode {
        case .imageAtIndex:
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        case .thumbnailAPI:
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = max(w, h)
            options[kCGImageSourceCreateThumbnailWithTransform] = false
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    // MARK: - Uploads

    private static func isRedraw(_ u: Upload) -> Bool {
        if case .redraw8 = u { return true }
        return false
    }

    /// A Metal format (plus a channel swizzle where needed) whose memory
    /// layout matches the decoded bytes.
    struct AsIs {
        let format: MTLPixelFormat
        /// Bytes are X R G B: read them as RGBA and swizzle.
        var xrgb = false
        var name: String {
            switch format {
            case .bgr10a2Unorm: "bgr10a2Unorm"
            case .rgba8Unorm_srgb: xrgb ? "rgba8Unorm_srgb (swizzled from XRGB)" : "rgba8Unorm_srgb"
            case .bgra8Unorm_srgb: "bgra8Unorm_srgb"
            default: "format \(format.rawValue)"
            }
        }
    }

    /// How the decoded bytes can go into a texture unchanged, for sRGB
    /// images only (anything else needs a colour-managed redraw).
    static func asIs(_ image: CGImage) -> AsIs? {
        guard image.colorSpace?.name == CGColorSpace.sRGB, image.bitsPerPixel == 32,
              !image.bitmapInfo.contains(.floatComponents) else { return nil }
        switch (image.bitsPerComponent, image.alphaInfo, image.byteOrderInfo) {
        case (10, .noneSkipFirst, .order32Little):
            return AsIs(format: .bgr10a2Unorm)
        case (8, .noneSkipLast, .orderDefault), (8, .noneSkipLast, .order32Big):
            return AsIs(format: .rgba8Unorm_srgb)
        case (8, .noneSkipFirst, .order32Little):
            return AsIs(format: .bgra8Unorm_srgb)
        case (8, .noneSkipFirst, .orderDefault), (8, .noneSkipFirst, .order32Big):
            return AsIs(format: .rgba8Unorm_srgb, xrgb: true)
        default:
            return nil
        }
    }

    private static func descriptor(_ a: AsIs, tw: Int, th: Int, mipmaps: Bool) -> MTLTextureDescriptor {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: a.format, width: tw, height: th, mipmapped: mipmaps)
        d.usage = [.shaderRead]
        if a.xrgb { d.swizzle = MTLTextureSwizzleChannels(red: .green, green: .blue, blue: .alpha, alpha: .one) }
        return d
    }

    /// CPU copy into a shared texture (`replace`), then optional mipmaps.
    private static func upload(_ pixels: Data, bytesPerRow: Int, as a: AsIs, tw: Int, th: Int, mipmaps: Bool,
                               device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        let d = descriptor(a, tw: tw, th: th, mipmaps: mipmaps)
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        pixels.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0,
                                           withBytes: $0.baseAddress!, bytesPerRow: bytesPerRow) }
        guard mipmaps else { return t }
        return wait(queue) { $0.generateMipmaps(for: t) } ? t : nil
    }

    /// Bytes into a shared buffer, then the GPU copies them into a private
    /// texture and builds mipmaps.
    private static func gpuCopy(_ pixels: Data, bytesPerRow: Int, as a: AsIs, tw: Int, th: Int,
                                device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        let length = bytesPerRow * th
        guard pixels.count >= length,
              let buffer = pixels.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: length, options: .storageModeShared) })
        else { return nil }
        let d = descriptor(a, tw: tw, th: th, mipmaps: true)
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let ok = wait(queue) { blit in
            blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: bytesPerRow, sourceBytesPerImage: length,
                      sourceSize: MTLSize(width: tw, height: th, depth: 1),
                      to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            blit.generateMipmaps(for: t)
        }
        return ok ? t : nil
    }

    private static func wait(_ queue: MTLCommandQueue, _ encode: (MTLBlitCommandEncoder) -> Void) -> Bool {
        guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return false }
        encode(blit)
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

    // MARK: - Colour check

    private enum SampleLayout { case bgra8, rgba8, xrgb8, packed10 }

    private static func layout(of a: AsIs) -> SampleLayout {
        switch a.format {
        case .bgr10a2Unorm: .packed10
        case .rgba8Unorm_srgb: a.xrgb ? .xrgb8 : .rgba8
        default: .bgra8
        }
    }

    private static let grid = 64

    /// B, G, R in 8-bit levels at a 64×64 grid of points.
    private static func sample(_ pixels: Data, w: Int, h: Int, bytesPerRow: Int, layout: SampleLayout) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(grid * grid * 3)
        func level10(_ v: UInt32) -> UInt8 { UInt8((Double(v) * 255 / 1023).rounded()) }
        pixels.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for gy in 0 ..< grid {
                for gx in 0 ..< grid {
                    let x = (gx * 2 + 1) * w / (grid * 2), y = (gy * 2 + 1) * h / (grid * 2)
                    let o = y * bytesPerRow + x * 4
                    switch layout {
                    case .bgra8:
                        out += [p[o], p[o + 1], p[o + 2]]
                    case .rgba8:
                        out += [p[o + 2], p[o + 1], p[o]]
                    case .xrgb8:
                        out += [p[o + 3], p[o + 2], p[o + 1]]
                    case .packed10:
                        let word = UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24
                        out += [level10(word & 0x3FF), level10(word >> 10 & 0x3FF), level10(word >> 20 & 0x3FF)]
                    }
                }
            }
        }
        return out
    }

    private static func maxDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return 255 }
        return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    private static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    private static func ms(since t: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - t) * 1000 }
    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
