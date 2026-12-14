import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a scene into bitmaps: the whole photo for the JPG, or a band of
/// rows for the DNG (so a large photo never needs a whole float bitmap).
enum DemoCanvas {
    /// A context whose drawing space is the scene's 300×200 (top-left
    /// origin), showing rows `rows` of a `width`×`height` photo.
    static func prepare(_ g: CGContext, width: Int, height: Int, rows: Range<Int>) {
        g.translateBy(x: 0, y: CGFloat(rows.count + rows.lowerBound))
        g.scaleBy(x: CGFloat(width) / 300, y: -CGFloat(height) / 200)
    }
}

enum DemoJPEG {
    /// The camera's embedded thumbnail: 160×120 (4:3), the 3:2 photo
    /// letterboxed between black bands of 7 rows, as Sony writes it.
    static func thumbnail(_ photo: CGImage) throws(DemoShoot.Failure) -> [UInt8] {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 160 * 4,
                                space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw .init("no memory for a thumbnail") }
        g.setFillColor(CGColor(gray: 0, alpha: 1))
        g.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        g.interpolationQuality = .high
        g.draw(photo, in: CGRect(x: 0, y: 7, width: 160, height: 106))
        guard let image = g.makeImage() else { throw .init("couldn't draw a thumbnail") }
        return [UInt8](try jpeg(image, quality: 0.8))
    }

    private static func jpeg(_ image: CGImage, quality: Double) throws(DemoShoot.Failure) -> Data {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw .init("couldn't encode a JPG") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw .init("couldn't encode a JPG") }
        return out as Data
    }

    /// The photo as the camera's JPG sees it: sRGB, 8 bits, every
    /// highlight brighter than white clipped to white.
    static func render(_ scene: DemoScene, width: Int, height: Int) throws(DemoShoot.Failure) -> CGImage {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw .init("no memory for a demo JPG") }
        DemoCanvas.prepare(g, width: width, height: height, rows: 0 ..< height)
        scene.draw(in: g)
        guard let image = g.makeImage() else { throw .init("couldn't draw a demo photo") }
        return image
    }

    /// `photo` as a JPG with `exif` (a TIFF block) as its only EXIF segment,
    /// right after the start marker.
    static func encode(_ photo: CGImage, exif: [UInt8], quality: Double = 0.86) throws(DemoShoot.Failure) -> Data {
        try splice(exif: exif, into: jpeg(photo, quality: quality))
    }

    /// Replaces a JPG's JFIF and EXIF segments with one EXIF segment holding
    /// `exif`, placed right after the start marker. Other segments (the
    /// colour profile) stay as they are.
    static func splice(exif: [UInt8], into jpeg: Data) throws(DemoShoot.Failure) -> Data {
        let b = [UInt8](jpeg)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { throw .init("not a JPG") }
        let app1 = Array("Exif".utf8) + [0, 0] + exif
        guard app1.count + 2 <= 0xFFFF else { throw .init("EXIF too large") }
        var out: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE1, UInt8((app1.count + 2) >> 8), UInt8((app1.count + 2) & 0xFF)] + app1
        var i = 2
        while i + 4 <= b.count, b[i] == 0xFF {
            let marker = b[i + 1]
            if marker == 0xDA { break }   // start of scan: the rest is image data
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            guard length >= 2, i + 2 + length <= b.count else { throw .init("malformed JPG") }
            let payload = b[(i + 4) ..< (i + 2 + length)]
            let isJFIF = marker == 0xE0 && payload.starts(with: Array("JFIF".utf8))
            let isExif = marker == 0xE1 && payload.starts(with: Array("Exif".utf8) + [0, 0])
            if !isJFIF && !isExif { out += b[i ..< (i + 2 + length)] }
            i += 2 + length
        }
        guard i + 1 < b.count, b[i] == 0xFF, b[i + 1] == 0xDA else { throw .init("malformed JPG") }
        out += b[i...]
        return Data(out)
    }
}

/// A RAW the way a camera writes one: a DNG holding a 12-bit Bayer (RGGB)
/// mosaic of the photo in linear light, which Core Image demosaics like
/// any camera's. The camera's colour space is linear sRGB, so the colour
/// matrix is sRGB's. Values are scaled down by `headroom` and lifted back by
/// the baseline exposure, so highlights the JPG clips stay in range.
enum DemoDNG {
    /// Three stops: the sunset's sun fits.
    static let headroom: Float = 8
    /// A stop and a half back up: the default render comes out near the
    /// JPG's brightness, a little darker and punchier, with the sun kept.
    static let baselineExposure: (Int32, Int32) = (150, 100)

    /// Rows drawn at a time: a band of floats, a few MB, not the whole photo.
    static let band = 64

    /// The scene drawn again in extended linear light, a band of rows at a
    /// time, sampled into the mosaic.
    static func encode(_ scene: DemoScene, width w: Int, height h: Int) throws(DemoShoot.Failure) -> Data {
        precondition(w % 2 == 0 && band % 2 == 0, "12-bit packing pairs pixels; bands keep the RGGB rows in step")
        var mosaic = [UInt8](repeating: 0, count: w * h * 3 / 2)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        var top = 0
        while top < h {
            let rows = top ..< min(top + band, h)
            guard let g = CGContext(data: nil, width: w, height: rows.count, bitsPerComponent: 32, bytesPerRow: w * 16,
                                    space: DemoScene.linear, bitmapInfo: info) else { throw .init("no memory for a demo RAW") }
            DemoCanvas.prepare(g, width: w, height: h, rows: rows)
            scene.draw(in: g)
            guard let data = g.data else { throw .init("couldn't draw a demo RAW") }
            let f = UnsafeBufferPointer(start: data.bindMemory(to: Float.self, capacity: w * rows.count * 4), count: w * rows.count * 4)
            mosaic.withUnsafeMutableBufferPointer { out in
                var o = rows.lowerBound * w * 3 / 2
                for r in 0 ..< rows.count {
                    // RGGB: even rows R G, odd rows G B (bands start on even rows).
                    let even = r % 2 == 0
                    var x = 0
                    while x < w {
                        let a = sample(f, (r * w + x) * 4 + (even ? 0 : 1))
                        let b = sample(f, (r * w + x + 1) * 4 + (even ? 1 : 2))
                        out[o] = UInt8(a >> 4)
                        out[o + 1] = UInt8((a & 0xF) << 4 | b >> 8)
                        out[o + 2] = UInt8(b & 0xFF)
                        o += 3
                        x += 2
                    }
                }
            }
            top = rows.upperBound
        }
        // XYZ (D65) → linear sRGB, the camera's "native" space.
        let matrix: [Double] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        let ifd = TIFFBlock.Directory([
            (254, .longs([0])),                         // the main image
            (256, .longs([UInt32(w)])),
            (257, .longs([UInt32(h)])),
            (258, .shorts([12])),
            (259, .shorts([1])),                        // uncompressed
            (262, .shorts([32803])),                    // CFA
            (271, .ascii("PhotoX")),
            (272, .ascii("Demo RAW")),
            (273, .longs([UInt32(TIFFBlock.leadingOffset)])),
            (274, .shorts([1])),
            (277, .shorts([1])),
            (278, .longs([UInt32(h)])),
            (279, .longs([UInt32(mosaic.count)])),
            (284, .shorts([1])),
            (305, .ascii(DemoExif.software)),
            (33421, .shorts([2, 2])),                   // CFA repeat
            (33422, .bytes([0, 1, 1, 2])),              // RGGB
            (50706, .bytes([1, 4, 0, 0])),              // DNG 1.4
            (50708, .ascii("PhotoX Demo")),
            (50710, .bytes([0, 1, 2])),
            (50711, .shorts([1])),
            (50717, .longs([4095])),                    // white level
            (50721, .signedRationals(matrix.map { (Int32(($0 * 10000).rounded()), 10000) })),
            (50728, .rationals([(1, 1), (1, 1), (1, 1)])),
            (50730, .signedRationals([baselineExposure])),
            (50778, .shorts([21])),                     // D65
        ])
        return Data(TIFFBlock(ifd, leading: mosaic).buffer)
    }

    @inline(__always)
    private static func sample(_ f: UnsafeBufferPointer<Float>, _ i: Int) -> UInt16 {
        let v = f[i] / headroom * 4095
        return v.isNaN || v <= 0 ? 0 : v >= 4095 ? 4095 : UInt16(v.rounded())
    }
}
