import Foundation
import PhotoXMetadata

/// The EXIF block of one demo JPG: what an A1 II writes that PhotoX reads
/// (capture time, exposure, lens, drive mode, burst position, focus point
/// and focal-plane AF points), with made-up values. Make and model say
/// SONY ILCE-1M2 because the Sony-specific features key on them; Software
/// says these are PhotoX's own demo files.
enum DemoExif {
    static let make = "SONY"
    static let model = "ILCE-1M2"
    static let software = "PhotoX demo shoot (generated)"

    /// The TIFF block for the JPG's APP1 segment; `thumbnail` (a 160×120
    /// JPEG, as Sony embeds) goes in IFD1, where the grid reads it.
    static func tiff(_ frame: DemoFrame, width: Int, height: Int, thumbnail: [UInt8]? = nil) -> [UInt8] {
        let shot = frame.scene.exposure
        let exif = TIFFBlock.Directory([
            (0x829A, .rationals([(1, UInt32(shot.shutterDenominator))])),
            (0x829D, .rationals([(UInt32((shot.aperture * 10).rounded()), 10)])),
            (0x8827, .shorts([UInt16(shot.iso)])),
            (0x9003, .ascii(frame.dateTime)),
            (0x9011, .ascii("+00:00")),
            (0x9291, .ascii(String(format: "%02d", frame.hundredths))),
            (0x920A, .rationals([(UInt32(shot.focalLength), 1)])),
            (0xA002, .longs([UInt32(width)])),
            (0xA003, .longs([UInt32(height)])),
            (0xA405, .shorts([UInt16(shot.focalLength)])),
            (0xA434, .ascii(shot.lens)),
            (0x927C, .makerNote(header: Array("SONY DSC ".utf8) + [0, 0, 0], sonyNote(frame, width: width, height: height))),
        ])
        let ifd0 = TIFFBlock.Directory([
            (0x010F, .ascii(make)),
            (0x0110, .ascii(model)),
            (0x0112, .shorts([1])),
            (0x0131, .ascii(software)),
            (0x8769, .directory(exif)),
        ])
        let ifd1 = thumbnail.map { jpeg in
            TIFFBlock.Directory([
                (0x0103, .shorts([6])),                     // JPEG
                (0x0201, .offsetOf(jpeg)),
                (0x0202, .longs([UInt32(jpeg.count)])),
            ])
        }
        return TIFFBlock(ifd0, ifd1: ifd1).buffer
    }

    /// The maker note: focus mode and location, focal-plane AF points, the
    /// focus frame size, and the drive mode, sequence number and frame index
    /// the burst detector reads. Blocks 0x9400/0x9402 are enciphered as the
    /// camera does.
    static func sonyNote(_ frame: DemoFrame, width: Int, height: Int) -> TIFFBlock.Directory {
        let focus = frame.focus
        let x = UInt16((focus.x * Double(width)).rounded()), y = UInt16((focus.y * Double(height)).rounded())
        // The A1 II's focus frame: 189×192 on its 8640×5760 photo.
        let frameW = UInt16((189 * Double(width) / 8640).rounded()), frameH = UInt16((192 * Double(height) / 5760).rounded())
        let inBurst = frame.burstIndex != nil
        return TIFFBlock.Directory([
            (0x201B, .bytes([3])),                                    // focus mode: AF-C
            (0x2027, .shorts([UInt16(width), UInt16(height), x, y])), // focus location
            (0x202A, .undefined(focalPlaneAF(gridPoints(around: focus)))),
            (0x2037, .undefined(TIFFBlock.u16(frameW) + TIFFBlock.u16(frameH) + TIFFBlock.u16(257))),
            (0x9400, .undefined(enciphered(block9400(fileIndex: UInt32(frame.burstIndex ?? 0))))),
            (0x9402, .undefined(enciphered(block9402()))),
            (0xB049, .shorts([inBurst ? 2 : 0])),                     // release mode: continuous or single
            (0xB04A, .shorts([UInt16((frame.burstIndex ?? -1) + 1)])), // sequence number (0: single)
        ])
    }

    /// The lit focal-plane points as the A1 II writes them: on its point
    /// grid (x = 14 + 18k, y = 240 + 20k on 640×480), starting on the
    /// subject and spiralling out (centre, right, then round clockwise).
    static func gridPoints(around focus: DemoScene.Focus) -> [(UInt16, UInt16)] {
        let spiral = [(0, 0), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1),
                      (2, -1), (2, 0), (2, 1), (-1, -2), (0, -2), (1, -2)]
        let cx = 14 + 18 * Int(((focus.x * 640 - 14) / 18).rounded())
        let cy = 240 + 20 * Int(((focus.y * 480 - 240) / 20).rounded())
        return spiral.prefix(min(focus.points, spiral.count)).map { dx, dy in
            (UInt16(min(max(cx + 18 * dx, 0), 639)), UInt16(min(max(cy + 20 * dy, 0), 479)))
        }
    }

    /// Focal-plane AF: version, point count, the grid as the camera states
    /// it (640×428), the points.
    static func focalPlaneAF(_ points: [(UInt16, UInt16)]) -> [UInt8] {
        var b: [UInt8] = [1, UInt8(points.count)] + TIFFBlock.u16(640) + TIFFBlock.u16(428)
        for (x, y) in points { b += TIFFBlock.u16(x) + TIFFBlock.u16(y) }
        b += [UInt8](repeating: 0, count: max(0, 66 - b.count))
        return b
    }

    /// Block 0x9400 in the ILCE-1M2 layout (first byte 0x3F, stored as
    /// 0x33): upright, and the frame's index within its burst.
    static func block9400(fileIndex: UInt32) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 456)
        b[0] = 0x3F
        b.replaceSubrange(0x12 ..< 0x16, with: TIFFBlock.u32(fileIndex + 1))
        b.replaceSubrange(0x1A ..< 0x1E, with: TIFFBlock.u32(fileIndex))
        b[0x29] = 1
        return b
    }

    /// Block 0x9402: AF-C, the camera's focus area mode and position.
    static func block9402() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 400)
        b[0] = 0x29
        b[0x16] = 0x80 | 3
        b[0x17] = 21
        b[0x2D] = 148
        return b
    }

    static func enciphered(_ plain: [UInt8]) -> [UInt8] { plain.map(SonyCipher.encipher) }
}
