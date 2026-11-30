import CoreGraphics
import CoreImage
import Foundation
import Metal

/// Full-resolution RAW decode through Core Image's `CIRAWFilter`.
///
/// On iOS, the Mac app's `RAWImageIODecoder` (CGImageSource with an empty
/// RAW dictionary) returns only the ARW's embedded 1616×1080 JPEG, measured
/// on the iPhone Duo in M2. `CIRAWFilter` is iOS's RAW engine; this renders
/// its output at scale 1.0 into packed 10-bit Display P3 (`CIFormat.RGB10`),
/// the HIF's layout, which the shared canvas uploader copies to the GPU
/// unchanged. The filter applies EXIF orientation itself, so the result is
/// orientation 1.
struct RAWCoreImageDecoder: ImageDecoder {
    /// One context for all decodes; intermediates aren't cached.
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Whether Core Image lists a Sony A1 II among supported cameras, plus
    /// how many Sony ILCE models it knows (for the report).
    static var a1IISupport: (listed: Bool, sonyModels: Int) {
        let models = CIRAWFilter.supportedCameraModels
        let sony = models.filter { $0.localizedCaseInsensitiveContains("ILCE") }
        return (sony.contains { $0.localizedCaseInsensitiveContains("ILCE-1M2") || $0.localizedCaseInsensitiveContains("ILCE-1 II") },
                sony.count)
    }

    func decode(url: URL) async throws -> DecodedImage {
        try await Task.detached(priority: .userInitiated) {
            try Self.decodeSync(url: url)
        }.value
    }

    private static func decodeSync(url: URL) throws -> DecodedImage {
        defer { context.clearCaches() }
        let start = CFAbsoluteTimeGetCurrent()
        guard let filter = CIRAWFilter(imageURL: url) else {
            throw DecodeError.sourceCreationFailed(url)
        }
        filter.scaleFactor = 1.0
        guard let output = filter.outputImage, let p3 = CGColorSpace(name: CGColorSpace.displayP3) else {
            throw DecodeError.imageCreationFailed(url)
        }
        // Render NOW into our own buffer. `createCGImage` defers Core Image's
        // work until the image is drawn, which hid the RAW processing inside
        // the "upload" timing. RGB10 is one little-endian 32-bit word per
        // pixel: red in bits 20–29, green 10–19, blue 0–9 (checked on a Mac).
        let extent = output.extent.integral
        let w = Int(extent.width), h = Int(extent.height), rowBytes = w * 4
        guard w > 0, h > 0 else { throw DecodeError.imageCreationFailed(url) }
        var pixels = Data(count: rowBytes * h)
        pixels.withUnsafeMutableBytes { raw in
            context.render(output, toBitmap: raw.baseAddress!, rowBytes: rowBytes, bounds: extent,
                           format: .RGB10, colorSpace: p3)
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 10, bitsPerPixel: 32, bytesPerRow: rowBytes,
                               space: p3,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                   | CGBitmapInfo.byteOrder32Little.rawValue
                                   | CGImagePixelFormatInfo.RGB101010.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw DecodeError.imageCreationFailed(url)
        }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return DecodedImage(cgImage: cg, orientation: 1, decodeMS: ms,
                            colorSpaceName: "CIRAWFilter→\(cg.colorSpace?.name as String? ?? "?")")
    }

    // MARK: - Direct to GPU (measurement only)

    /// Renders the RAW straight into a mipmapped GPU texture with a Metal
    /// Core Image context, skipping the CGImage and the CPU 8-bit copy. The
    /// shared texture cache can only be filled from CGImages, so the viewer
    /// can't display this yet; the comparison test times it to see whether
    /// changing the shared cache would pay off. Returns (ms, texture MB).
    /// One Metal device, queue and Core Image context for every direct render,
    /// so the timing doesn't include context setup.
    static let gpuDevice = MTLCreateSystemDefaultDevice()
    static let gpuQueue = gpuDevice?.makeCommandQueue()
    static let gpuContext: CIContext? = gpuDevice.map { CIContext(mtlDevice: $0, options: [.cacheIntermediates: false]) }

    /// Returns the render time and the app footprint right after the render
    /// (the texture is still alive then).
    static func renderToTexture(url: URL, maxSide: Int) async throws -> (ms: Double, footprintMB: Int) {
        let start = CFAbsoluteTimeGetCurrent()
        guard let device = gpuDevice, let queue = gpuQueue, let gpuContext,
              let filter = CIRAWFilter(imageURL: url) else {
            throw DecodeError.sourceCreationFailed(url)
        }
        defer { gpuContext.clearCaches() }
        filter.scaleFactor = 1.0
        guard let output = filter.outputImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw DecodeError.imageCreationFailed(url)
        }
        let extent = output.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        guard max(w, h) <= maxSide else { throw DirectRenderError.exceedsGPULimit }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d), let cmd = queue.makeCommandBuffer() else {
            throw DirectRenderError.textureFailed
        }
        // Core Image's origin is bottom-left; flipping doesn't change the
        // cost, so the image is rendered as is.
        gpuContext.render(output.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)),
                          to: texture, commandBuffer: cmd, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                          colorSpace: srgb)
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        guard await GPUWait.commitAndWait(cmd) else { throw DirectRenderError.gpuFailed }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        return (ms, MemoryInfo.footprintMB)
    }

    enum DirectRenderError: Error {
        case exceedsGPULimit
        case textureFailed
        case gpuFailed
    }
}
