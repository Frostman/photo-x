import CoreGraphics
import ImageIO
import Metal
import XCTest
@testable import PhotoX

/// The canvas uploader's direct path (bytes copied or repacked, no redraw)
/// must show the same colours as the redraw it replaces. Each test builds a
/// small image in one decoder layout, uploads it both ways, reads every texel
/// back on the GPU, and compares them as the shader sees them (linear
/// Display P3), in 8-bit levels.
final class TextureUploadTests: XCTestCase {
    private var device: MTLDevice!
    private var queue: MTLCommandQueue!
    private var readKernel: MTLComputePipelineState!

    private static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void readTexels(texture2d<float, access::read> tex [[texture(0)]],
                           device float4 *out [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= tex.get_width() || gid.y >= tex.get_height()) return;
        out[gid.y * tex.get_width() + gid.x] = tex.read(gid);
    }
    """

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("no Metal device")
        }
        let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
        let function = try XCTUnwrap(library.makeFunction(name: "readTexels"))
        self.device = device
        self.queue = queue
        self.readKernel = try device.makeComputePipelineState(function: function)
    }

    private static let width = 16, height = 8

    /// A deterministic spread of colours, 0…1 per channel.
    private static func colour(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double) {
        (Double(x) / Double(width - 1), Double(y) / Double(height - 1), Double((x * 7 + y * 3) % 11) / 10)
    }

    /// `rowPadding` extra bytes end every row, as decoders often leave.
    private static func image(bitsPerComponent: Int, bitsPerPixel: Int = 32, bitmapInfo: UInt32,
                              space: CFString = CGColorSpace.sRGB, colorSpace: CGColorSpace? = nil,
                              rowPadding: Int = 0,
                              pixel: (Double, Double, Double) -> [UInt8]) throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0 ..< height {
            for x in 0 ..< width {
                let c = colour(x, y)
                bytes += pixel(c.r, c.g, c.b)
            }
            bytes += [UInt8](repeating: 0xA5, count: rowPadding)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: bitsPerComponent,
                                     bitsPerPixel: bitsPerPixel, bytesPerRow: width * bitsPerPixel / 8 + rowPadding,
                                     space: colorSpace ?? XCTUnwrap(CGColorSpace(name: space)),
                                     bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private static func level8(_ v: Double) -> UInt8 { UInt8((v * 255).rounded()) }

    /// HIF's layout (and Core Image RAW on iOS, in Display P3): X2 R10 G10
    /// B10 in a little-endian 32-bit word.
    private func packed10(_ space: CFString = CGColorSpace.sRGB, rowPadding: Int = 0) throws -> CGImage {
        try Self.image(bitsPerComponent: 10,
                       bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
                           | CGImagePixelFormatInfo.RGB101010.rawValue,
                       space: space, rowPadding: rowPadding) { r, g, b in
            let q = { (v: Double) in UInt32((v * 1023).rounded()) }
            let word = q(r) << 20 | q(g) << 10 | q(b)
            return [UInt8(word & 0xFF), UInt8(word >> 8 & 0xFF), UInt8(word >> 16 & 0xFF), UInt8(word >> 24)]
        }
    }

    func test_packed10_goesUpAsBGR10A2_andMatchesRedraw() throws {
        try check(packed10(), expect: .bgr10a2Unorm)
    }

    func test_packed10P3_goesUpAsBGR10A2P3_andMatchesRedraw() throws {
        try check(packed10(CGColorSpace.displayP3), expect: .bgr10a2Unorm, displayP3: true)
    }

    /// ImageIO RAW on the Mac: 16-bit R G B X, little endian, Display P3.
    private func rgbx16P3(rowPadding: Int = 0, byteOrder: CGImageByteOrderInfo = .order16Little) throws -> CGImage {
        try Self.image(bitsPerComponent: 16, bitsPerPixel: 64,
                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | byteOrder.rawValue,
                       space: CGColorSpace.displayP3, rowPadding: rowPadding) { r, g, b in
            [r, g, b, 1].flatMap { v -> [UInt8] in
                let q = UInt16((v * 65535).rounded())
                return byteOrder == .order16Big ? [UInt8(q >> 8), UInt8(q & 0xFF)] : [UInt8(q & 0xFF), UInt8(q >> 8)]
            }
        }
    }

    func test_rgbx16P3_isRepackedToBGR10A2P3_andMatchesRedraw() throws {
        let image = try rgbx16P3()
        XCTAssertEqual(TextureUpload.layout(for: image)?.from16Bit, true)
        try check(image, expect: .bgr10a2Unorm, displayP3: true)
    }

    /// Rows longer than the pixels: the copy and the repack must use the
    /// image's own stride.
    func test_paddedRows_packed10_and_rgbx16() throws {
        try check(packed10(rowPadding: 24), expect: .bgr10a2Unorm)
        try check(rgbx16P3(rowPadding: 40), expect: .bgr10a2Unorm, displayP3: true)
    }

    /// Layouts that look close but don't match a Metal format byte for byte.
    func test_nearMissLayouts_haveNoDirectPath() throws {
        let xrgbBig = try Self.image(bitsPerComponent: 8, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) { r, g, b in
            [0, Self.level8(r), Self.level8(g), Self.level8(b)]
        }
        XCTAssertNil(TextureUpload.layout(for: xrgbBig), "X R G B bytes")
        XCTAssertNil(TextureUpload.layout(for: try rgbx16P3(byteOrder: .order16Big)), "16-bit big endian")
        let float = try Self.image(bitsPerComponent: 32, bitsPerPixel: 128,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                       | CGImageByteOrderInfo.order32Little.rawValue) { r, g, b in
            [r, g, b, 1].flatMap { withUnsafeBytes(of: Float($0)) { Array($0) } }
        }
        XCTAssertNil(TextureUpload.layout(for: float), "float")
        // They still upload, through the redraw.
        for image in [xrgbBig, float] {
            XCTAssertEqual(try TextureUpload.makeTexture(image, device: device, queue: queue, mipmaps: false)
                .texture.pixelFormat, .bgra8Unorm_srgb)
        }
    }

    /// Untagged (device RGB) images are treated as sRGB, not widened to P3.
    func test_deviceRGB_isRedrawnAsSRGB() throws {
        let image = try Self.image(bitsPerComponent: 8, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
                                   colorSpace: CGColorSpaceCreateDeviceRGB()) { r, g, b in
            [Self.level8(r), Self.level8(g), Self.level8(b), 255]
        }
        XCTAssertNil(TextureUpload.layout(for: image))
        XCTAssertFalse(try TextureUpload.makeTexture(image, device: device, queue: queue, mipmaps: false).displayP3)
    }

    /// JPG's layout via `ImageAtIndex`: R G B X bytes.
    func test_rgbx8_goesUpAsRGBA8sRGB_andMatchesRedraw() throws {
        let image = try Self.image(bitsPerComponent: 8, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) { r, g, b in
            [Self.level8(r), Self.level8(g), Self.level8(b), 0x5A]
        }
        try check(image, expect: .rgba8Unorm_srgb)
    }

    /// Core Image RAW output on iOS: B G R A bytes, premultiplied, opaque.
    func test_bgra8_goesUpAsBGRA8sRGB_andMatchesRedraw() throws {
        let image = try Self.image(bitsPerComponent: 8,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                       | CGImageByteOrderInfo.order32Little.rawValue) { r, g, b in
            [Self.level8(b), Self.level8(g), Self.level8(r), 255]
        }
        try check(image, expect: .bgra8Unorm_srgb)
    }

    /// Neither sRGB nor Display P3: redrawn, into Display P3.
    func test_adobeRGB_isRedrawnIntoP3() throws {
        let image = try Self.image(bitsPerComponent: 8, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
                                   space: CGColorSpace.adobeRGB1998) { r, g, b in
            [Self.level8(r), Self.level8(g), Self.level8(b), 255]
        }
        XCTAssertNil(TextureUpload.layout(for: image))
        let uploaded = try TextureUpload.makeTexture(image, device: device, queue: queue, mipmaps: false)
        XCTAssertEqual(uploaded.texture.pixelFormat, .bgra8Unorm_srgb)
        XCTAssertFalse(uploaded.gammaEncoded)
        XCTAssertTrue(uploaded.displayP3)
    }

    /// The upload with mipmaps (as the cache does it) returns only once
    /// level 1 holds the 2×2 averages of level 0.
    func test_mipmaps_areGeneratedBeforeReturn() throws {
        let uploaded = try TextureUpload.makeTexture(packed10(), device: device, queue: queue)
        let t = uploaded.texture
        XCTAssertGreaterThan(t.mipmapLevelCount, 1)
        func words(_ level: Int) -> [UInt32] {
            let w = max(t.width >> level, 1), h = max(t.height >> level, 1)
            var out = [UInt32](repeating: 0, count: w * h)
            out.withUnsafeMutableBytes {
                t.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level)
            }
            return out
        }
        let l0 = words(0), l1 = words(1)
        let w0 = t.width, w1 = t.width / 2
        var worst = 0
        for y in 0 ..< t.height / 2 {
            for x in 0 ..< w1 {
                for shift in [0, 10, 20] {
                    let quad = [l0[(2 * y) * w0 + 2 * x], l0[(2 * y) * w0 + 2 * x + 1],
                                l0[(2 * y + 1) * w0 + 2 * x], l0[(2 * y + 1) * w0 + 2 * x + 1]]
                    let mean = quad.map { Int($0 >> UInt32(shift) & 0x3FF) }.reduce(0, +) / 4
                    worst = max(worst, abs(Int(l1[y * w1 + x] >> UInt32(shift) & 0x3FF) - mean))
                }
            }
        }
        XCTAssertLessThanOrEqual(worst, 2, "level 1 isn't the average of level 0 (in 10-bit steps)")
    }

    // MARK: - The canvas shader itself

    /// sRGB 10-bit source: linearised, converted to P3, encoded for the layer.
    /// The expected value comes from Core Graphics' own colour conversion.
    func test_canvasShader_packed10sRGB_matchesCoreGraphicsP3() throws {
        let uploaded = try TextureUpload.makeTexture(packed10(), device: device, queue: queue, mipmaps: false)
        try expectCanvas(uploaded, from: CGColorSpace.sRGB) { c in (quantise(c.r, 1023), quantise(c.g, 1023), quantise(c.b, 1023)) }
    }

    /// sRGB 8-bit source (`_srgb` format: the sampler linearises).
    func test_canvasShader_rgbx8sRGB_matchesCoreGraphicsP3() throws {
        let image = try Self.image(bitsPerComponent: 8, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) { r, g, b in
            [Self.level8(r), Self.level8(g), Self.level8(b), 255]
        }
        let uploaded = try TextureUpload.makeTexture(image, device: device, queue: queue, mipmaps: false)
        try expectCanvas(uploaded, from: CGColorSpace.sRGB) { c in (quantise(c.r, 255), quantise(c.g, 255), quantise(c.b, 255)) }
    }

    /// P3 10-bit source passes straight through.
    func test_canvasShader_packed10P3_passesThrough() throws {
        let uploaded = try TextureUpload.makeTexture(packed10(CGColorSpace.displayP3), device: device, queue: queue,
                                                     mipmaps: false)
        try expectCanvas(uploaded, from: CGColorSpace.displayP3) { c in (quantise(c.r, 1023), quantise(c.g, 1023), quantise(c.b, 1023)) }
    }

    /// Clipping overlay: magenta where a channel is ≥ 0.99, blue where all
    /// are ≤ 0.02, same colours as on the old sRGB layer.
    func test_canvasShader_clippingOverlayColours() throws {
        let uploaded = try TextureUpload.makeTexture(packed10(), device: device, queue: queue, mipmaps: false)
        let out = try renderCanvas(uploaded, showClipping: true)
        // (15, 0): red = 1.0 → clipped. (0, 0): black → crushed.
        let magenta = try p3(of: (1, 0, 1), from: CGColorSpace.sRGB)
        let blue = try p3(of: (0, Self.srgbEncode(0.4), 1), from: CGColorSpace.sRGB)
        XCTAssertLessThan(distance(out[15], magenta), 0.004, "clipped highlight")
        XCTAssertLessThan(distance(out[0], blue), 0.004, "crushed shadow")
    }

    private func expectCanvas(_ uploaded: TextureUpload.Uploaded, from space: CFString,
                              source: ((r: Double, g: Double, b: Double)) -> (Double, Double, Double)) throws {
        let out = try renderCanvas(uploaded)
        var worst: Float = 0
        for y in 0 ..< Self.height {
            for x in 0 ..< Self.width {
                let want = try p3(of: source(Self.colour(x, y)), from: space)
                worst = max(worst, distance(out[y * Self.width + x], want))
            }
        }
        XCTAssertLessThan(worst, 0.004, "canvas output differs from Core Graphics' P3 by \(worst)")
    }

    /// Runs the canvas's own `vertex_main` + `fragment_main` over a target the
    /// size of the texture (one fragment per texel, at its centre) in the
    /// layer's format, and returns the encoded P3 values it wrote.
    private func renderCanvas(_ uploaded: TextureUpload.Uploaded, showClipping: Bool = false) throws -> [SIMD3<Float>] {
        let library = try XCTUnwrap(device.makeDefaultLibrary(bundle: .main))
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = library.makeFunction(name: "vertex_main")
        pd.fragmentFunction = library.makeFunction(name: "fragment_main")
        pd.colorAttachments[0].pixelFormat = CanvasRenderer.layerPixelFormat
        let pipeline = try device.makeRenderPipelineState(descriptor: pd)
        let w = uploaded.texture.width, h = uploaded.texture.height
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: CanvasRenderer.layerPixelFormat,
                                                          width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget]
        td.storageMode = .private
        let target = try XCTUnwrap(device.makeTexture(descriptor: td))
        let readback = try XCTUnwrap(device.makeBuffer(length: w * h * 4, options: .storageModeShared))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cmd.makeRenderCommandEncoder(descriptor: pass))
        // Same layout as CanvasRenderer.quadVertices, orientation 1, full target.
        let quad: [SIMD4<Float>] = [SIMD4(-1, -1, 0, 1), SIMD4(1, -1, 1, 1), SIMD4(-1, 1, 0, 0),
                                    SIMD4(1, -1, 1, 1), SIMD4(1, 1, 1, 0), SIMD4(-1, 1, 0, 0)]
        quad.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
        // CanvasRenderer.FragmentUniforms.
        var uniforms: (Int32, Int32, Float, Int32, Int32) = (showClipping ? 1 : 0, 0, 0.15,
                                                             uploaded.gammaEncoded ? 1 : 0,
                                                             uploaded.displayP3 ? 1 : 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 0)
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(uploaded.texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        enc.endEncoding()
        let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertEqual(cmd.status, .completed)
        let words = UnsafeBufferPointer(start: readback.contents().assumingMemoryBound(to: UInt32.self), count: w * h)
        // bgr10a2Unorm: blue in bits 0–9, green 10–19, red 20–29.
        return words.map { SIMD3(Float($0 >> 20 & 0x3FF), Float($0 >> 10 & 0x3FF), Float($0 & 0x3FF)) / 1023 }
    }

    /// An encoded colour in `space`, converted by Core Graphics to encoded P3.
    private func p3(of c: (Double, Double, Double), from space: CFString) throws -> SIMD3<Float> {
        let src = try XCTUnwrap(CGColor(colorSpace: XCTUnwrap(CGColorSpace(name: space)),
                                        components: [c.0, c.1, c.2, 1]))
        let out = try XCTUnwrap(src.converted(to: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)),
                                              intent: .relativeColorimetric, options: nil)?.components)
        return SIMD3(Float(out[0]), Float(out[1]), Float(out[2]))
    }

    private func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
    }

    private static func srgbEncode(_ l: Double) -> Double {
        l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
    }

    /// A real A1 II HIF through `PreviewDecoder` (thumbnail API at full size)
    /// has the same pixels as `ImageAtIndex`, at full size.
    func test_previewDecoder_HIF_matchesImageAtIndex() async throws {
        guard let hif = try? FileManager.default.contentsOfDirectory(at: RepoSample.url, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension.uppercased() == "HIF" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            .first else { throw XCTSkip("no HIF in sample/") }
        let decoded = try await PreviewDecoder().decode(url: hif)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(hif as CFURL, nil))
        let reference = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let img = decoded.cgImage
        // The point of the change: the decoded HIF goes up without a redraw.
        XCTAssertEqual(TextureUpload.layout(for: img)?.format, .bgr10a2Unorm)
        XCTAssertEqual(img.colorSpace?.name, reference.colorSpace?.name)
        XCTAssertEqual(img.width, reference.width)
        XCTAssertEqual(img.height, reference.height)
        // Same layout, so the bytes compare directly (no redraw: the VM
        // decodes HEVC in software and the suite has a 60 s cap).
        XCTAssertEqual(img.bitmapInfo, reference.bitmapInfo)
        XCTAssertEqual(img.bitsPerPixel, reference.bitsPerPixel)
        let a = try XCTUnwrap(img.dataProvider?.data as Data?)
        let b = try XCTUnwrap(reference.dataProvider?.data as Data?)
        let w = reference.width, h = reference.height, bpp = reference.bitsPerPixel / 8
        var worst = 0
        a.withUnsafeBytes { pa in
            b.withUnsafeBytes { pb in
                for gy in 0 ..< 64 {
                    for gx in 0 ..< 64 {
                        let x = (gx * 2 + 1) * w / 128, y = (gy * 2 + 1) * h / 128
                        let oa = y * img.bytesPerRow + x * bpp, ob = y * reference.bytesPerRow + x * bpp
                        for i in 0 ..< bpp {
                            // Packed 10-bit: the top two bits are unused.
                            let mask: UInt8 = reference.bitsPerComponent == 10 && i == 3 ? 0x3F : 0xFF
                            if pa[oa + i] & mask != pb[ob + i] & mask { worst = max(worst, 1 + i) }
                        }
                    }
                }
            }
        }
        // Any differing byte fails (worst > 0 names the byte + 1).
        XCTAssertEqual(worst, 0, "thumbnail-API decode differs from ImageAtIndex")
    }

    // MARK: - helpers

    private func check(_ image: CGImage, expect format: MTLPixelFormat, displayP3: Bool = false) throws {
        XCTAssertEqual(TextureUpload.layout(for: image)?.format, format)
        let direct = try TextureUpload.makeTexture(image, device: device, queue: queue, mipmaps: false)
        let redraw = try TextureUpload.makeTexture(image, device: device, queue: queue, allowDirect: false,
                                                   mipmaps: false)
        XCTAssertEqual(direct.texture.pixelFormat, format)
        XCTAssertEqual(direct.displayP3, displayP3)
        XCTAssertEqual(redraw.texture.pixelFormat, .bgra8Unorm_srgb)
        XCTAssertEqual(redraw.displayP3, displayP3, "the redraw keeps sRGB images sRGB, others go to P3")
        XCTAssertFalse(redraw.gammaEncoded)
        let got = try linearTexels(direct)
        let want = try linearTexels(redraw)
        var worst = 0
        for (g, w) in zip(got.map { asShown($0, direct) }, want.map { asShown($0, redraw) }) {
            for c in 0 ..< 3 { worst = max(worst, abs(Int(Self.encode(g[c])) - Int(Self.encode(w[c])))) }
        }
        XCTAssertLessThanOrEqual(worst, 1, "\(format): direct colours differ from the redraw by \(worst) levels")
        // Spot-check one texel against the source colour (in the source's own
        // primaries), so a swapped channel order can't pass by being wrong in
        // both paths.
        let (x, y) = (11, 5)
        let c = Self.colour(x, y)
        let texel = got[y * Self.width + x]
        for (i, v) in [c.r, c.g, c.b].enumerated() {
            XCTAssertLessThanOrEqual(abs(Int(Self.encode(texel[i])) - Int(Self.level8(v))), 1, "channel \(i)")
        }
    }

    /// Every texel as the GPU reads it, in linear light in the texture's own
    /// primaries (what the canvas shader has after its own linearisation for
    /// gamma-encoded ones).
    private func linearTexels(_ uploaded: TextureUpload.Uploaded) throws -> [SIMD3<Float>] {
        let t = uploaded.texture
        let count = t.width * t.height
        let buffer = try XCTUnwrap(device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride,
                                                     options: .storageModeShared))
        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cmd.makeComputeCommandEncoder())
        enc.setComputePipelineState(readKernel)
        enc.setTexture(t, index: 0)
        enc.setBuffer(buffer, offset: 0, index: 0)
        enc.dispatchThreadgroups(MTLSize(width: (t.width + 7) / 8, height: (t.height + 7) / 8, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertEqual(cmd.status, .completed)
        let texels = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float>.self),
                                         count: count).map { SIMD3($0.x, $0.y, $0.z) }
        guard uploaded.gammaEncoded else { return texels }
        return texels.map { SIMD3(Self.linear($0.x), Self.linear($0.y), Self.linear($0.z)) }
    }

    /// Linear Display P3, as the shader composes (`srgbToP3` in `Shaders.metal`).
    private func asShown(_ c: SIMD3<Float>, _ uploaded: TextureUpload.Uploaded) -> SIMD3<Float> {
        guard !uploaded.displayP3 else { return c }
        return SIMD3((SIMD3<Float>(0.8224621, 0.1775380, 0) * c).sum(),
                     (SIMD3<Float>(0.0331941, 0.9668058, 0) * c).sum(),
                     (SIMD3<Float>(0.0170827, 0.0723974, 0.9105199) * c).sum())
    }

    /// sRGB transfer function, as in `Shaders.metal`.
    private static func linear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ l: Float) -> UInt8 {
        let c = l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
        return UInt8((min(max(c, 0), 1) * 255).rounded())
    }
}

/// Rounds each channel to `levels` steps, as the stored texture holds it.
private func quantise(_ v: Double, _ levels: Double) -> Double { (v * levels).rounded() / levels }

