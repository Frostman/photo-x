import Accelerate
import CoreGraphics
import Foundation
@preconcurrency import Metal

/// Gets a decoded `CGImage` onto the GPU for the canvas.
///
/// Images in sRGB or Display P3 whose bytes match a Metal pixel format go in
/// unchanged: packed 10-bit (A1 II HIF, Core Image RAW on iOS), 8-bit (JPG).
/// 16-bit RGBX (ImageIO RAW on the Mac) is repacked to 10 bits with vImage,
/// a few milliseconds. Anything else is redrawn by Core Graphics into 8-bit
/// BGRA: wide-gamut images into Display P3, everything else (untagged or
/// device RGB included) into sRGB. The redraw is a full CPU pass (~100 ms
/// for an A1 II HIF on an iPhone, more with a colour conversion).
///
/// Known: packed 10-bit has no `_srgb` format, so its bilinear filtering and
/// mipmaps average sRGB-encoded values; 8-bit `_srgb` textures average in
/// linear light. Fine high-contrast detail at fit zoom can look a touch
/// darker on 10-bit images.
///
/// Every texture holds values encoded with the sRGB curve (Display P3 uses
/// the same curve). `_srgb` formats are linearised by the sampler; the
/// shader linearises the rest (`gammaEncoded`) and converts sRGB to the
/// canvas's Display P3 (`displayP3`).
enum TextureUpload {
    /// How an image's bytes become a texture without a redraw.
    struct Layout: Equatable, Sendable {
        let format: MTLPixelFormat
        /// Display P3 primaries; otherwise sRGB.
        let displayP3: Bool
        /// 16-bit RGBX repacked to packed 10-bit before the copy.
        var from16Bit = false

        /// The texture holds sRGB-curve values that the sampler returns as
        /// they are (packed 10-bit has no `_srgb` format), so the shader
        /// has to linearise them.
        var gammaEncoded: Bool { format == .bgr10a2Unorm }

        var name: String {
            let f = switch format {
            case .bgr10a2Unorm: from16Bit ? "bgr10a2Unorm (from 16-bit)" : "bgr10a2Unorm"
            case .rgba8Unorm_srgb: "rgba8Unorm_srgb"
            case .bgra8Unorm_srgb: "bgra8Unorm_srgb"
            default: "format \(format.rawValue)"
            }
            return displayP3 ? f + " P3" : f
        }
    }

    struct Uploaded {
        let texture: MTLTexture
        let gammaEncoded: Bool
        let displayP3: Bool
    }

    enum UploadError: Error {
        case contextCreationFailed
        case textureCreationFailed
        case repackFailed
        case mipmapsFailed
    }

    /// How `image`'s bytes can go into a texture without a redraw, or nil.
    /// sRGB or Display P3, non-float, in a layout listed here.
    static func layout(for image: CGImage) -> Layout? {
        let space = image.colorSpace?.name
        guard space == CGColorSpace.sRGB || space == CGColorSpace.displayP3,
              !image.bitmapInfo.contains(.floatComponents) else { return nil }
        let p3 = space == CGColorSpace.displayP3
        switch (image.bitsPerPixel, image.bitsPerComponent, image.alphaInfo, image.byteOrderInfo,
                image.pixelFormatInfo) {
        case (32, 10, .noneSkipFirst, .order32Little, .RGB101010):
            // A 32-bit little-endian word with blue in bits 0–9, green
            // 10–19, red 20–29 and two unused bits: Metal's bgr10a2Unorm.
            return Layout(format: .bgr10a2Unorm, displayP3: p3)
        case (32, 8, .noneSkipLast, .orderDefault, .packed), (32, 8, .noneSkipLast, .order32Big, .packed):
            return Layout(format: .rgba8Unorm_srgb, displayP3: p3)
        case (32, 8, .noneSkipFirst, .order32Little, .packed), (32, 8, .premultipliedFirst, .order32Little, .packed):
            return Layout(format: .bgra8Unorm_srgb, displayP3: p3)
        case (64, 16, .noneSkipLast, .order16Little, .packed):
            return Layout(format: .bgr10a2Unorm, displayP3: p3, from16Bit: true)
        default:
            return nil
        }
    }

    /// Uploads `image` into a shared-storage texture: without a redraw when
    /// its layout allows (`allowDirect`), otherwise through the 8-bit redraw.
    /// With `mipmaps`, the mip chain is generated on `queue` and waited for:
    /// the canvas samples the mips and draws on another queue, which
    /// wouldn't wait for this one. Blocks the calling thread; call it off the
    /// main actor.
    static func makeTexture(_ image: CGImage, device: MTLDevice, queue: MTLCommandQueue,
                            allowDirect: Bool = true, mipmaps: Bool = true) throws -> Uploaded {
        let width = image.width, height = image.height
        let region = MTLRegionMake2D(0, 0, width, height)
        let chosen: Layout
        let texture: MTLTexture
        guard width > 0, height > 0 else { throw UploadError.textureCreationFailed }
        let direct: (Layout, Data)? = {
            guard allowDirect, let match = Self.layout(for: image),
                  let pixels = image.dataProvider?.data as Data?,
                  pixels.count >= image.bytesPerRow * height else { return nil }
            guard match.from16Bit else { return (match, pixels) }
            // A failed repack falls through to the redraw.
            return (try? repack16To10(pixels, width: width, height: height, bytesPerRow: image.bytesPerRow))
                .map { (match, $0) }
        }()
        if let (match, pixels) = direct {
            chosen = match
            texture = try makeEmpty(chosen.format, width: width, height: height, mipmaps: mipmaps, device: device)
            let rowBytes = chosen.from16Bit ? width * 4 : image.bytesPerRow
            pixels.withUnsafeBytes {
                texture.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: rowBytes)
            }
        } else {
            let p3 = image.colorSpace?.isWideGamutRGB == true
            chosen = Layout(format: .bgra8Unorm_srgb, displayP3: p3)
            guard let bitmap = redrawBGRA8(image, displayP3: p3), let base = bitmap.data else {
                throw UploadError.contextCreationFailed
            }
            texture = try makeEmpty(chosen.format, width: width, height: height, mipmaps: mipmaps, device: device)
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bitmap.bytesPerRow)
        }
        if mipmaps {
            guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else {
                throw UploadError.mipmapsFailed
            }
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            guard cmd.status == .completed else { throw UploadError.mipmapsFailed }
        }
        return Uploaded(texture: texture, gammaEncoded: chosen.gammaEncoded, displayP3: chosen.displayP3)
    }

    /// The redraw: 8-bit BGRA, premultiplied first, little endian, in sRGB
    /// or Display P3, converted from the image's own colour space. The pixels
    /// are the returned context's `data`.
    static func redrawBGRA8(_ image: CGImage, displayP3: Bool = false) -> CGContext? {
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    /// 16-bit R G B X (little endian) → packed 10-bit words, blue in the low
    /// bits (bgr10a2Unorm). The X channel is dropped.
    private static func repack16To10(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int) throws -> Data {
        var packed = Data(count: width * height * 4)
        let error: vImage_Error = pixels.withUnsafeBytes { src in
            packed.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: src.baseAddress!),
                                      height: vImagePixelCount(height), width: vImagePixelCount(width),
                                      rowBytes: bytesPerRow)
                var d = vImage_Buffer(data: dst.baseAddress!, height: vImagePixelCount(height),
                                      width: vImagePixelCount(width), rowBytes: width * 4)
                // Destination A R G B ← source channels X R G B (3, 0, 1, 2).
                let permute: [UInt8] = [3, 0, 1, 2]
                return vImageConvert_ARGB16UToXRGB2101010(&s, &d, 0, 1023, permute, vImage_Flags(kvImageNoFlags))
            }
        }
        guard error == kvImageNoError else { throw UploadError.repackFailed }
        return packed
    }

    private static func makeEmpty(_ format: MTLPixelFormat, width: Int, height: Int, mipmaps: Bool,
                                  device: MTLDevice) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                         mipmapped: mipmaps)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw UploadError.textureCreationFailed }
        return texture
    }
}
