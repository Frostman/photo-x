import CoreGraphics
import Foundation
import PhotoXFiles
import PhotoXModel

/// Reads and decodes what the viewer shows for a photo: its HIF/JPG (or a
/// lone ARW's largest embedded JPEG), or the ARW itself decoded. The viewer
/// and the Labs benchmarks both go through here, so a benchmark times
/// exactly what the viewer does.
public enum ImageLoader {
    /// Which image of a photo.
    public enum Variant: Sendable, Equatable {
        /// The HIF/JPG, or a lone ARW's embedded JPEG.
        case standard
        /// The ARW, decoded.
        case raw
    }

    /// The decoded ARW (or DNG), upright, no larger than `maxPixelSize`
    /// (nil: full size). Reads the whole file once.
    public static func loadRAW(_ photo: Photo, in folder: URL, using fs: some FileSystem, maxPixelSize: Int?) throws -> CGImage {
        try RawDecoder.decode(readRAW(photo, in: folder, using: fs), kind: rawKind(photo), maxPixelSize: maxPixelSize)
    }

    /// `loadRAW`, and the RAW's full size, upright (see `RawDecoder.decodeSized`).
    public static func loadRAWSized(_ photo: Photo, in folder: URL, using fs: some FileSystem,
                                    maxPixelSize: Int?) throws -> (image: CGImage, fullSize: CGSize) {
        try RawDecoder.decodeSized(readRAW(photo, in: folder, using: fs), kind: rawKind(photo), maxPixelSize: maxPixelSize)
    }

    /// Whether `photo` has a RAW this device decodes: any DNG (it describes
    /// itself), an ARW only from a body Core Image knows (`cameraModel`,
    /// the photo's EXIF model).
    public static func canDecodeRAW(_ photo: Photo, cameraModel: String?) -> Bool {
        photo.raw != nil && (rawKind(photo) == .dng || RawDecoder.supports(cameraModel: cameraModel))
    }

    /// The format of `photo`'s RAW file (ARW when it has none).
    public static func rawKind(_ photo: Photo) -> RawDecoder.Kind {
        RawDecoder.Kind(fileName: photo.raw?.name ?? "")
    }

    /// The bytes `loadRAW` decodes: the whole ARW.
    public static func readRAW(_ photo: Photo, in folder: URL, using fs: some FileSystem) throws -> Data {
        guard let raw = photo.raw else { throw ImageDecoder.Failure(reason: "no RAW file") }
        return try fs.read(raw.url(in: folder), offset: 0, length: maxWholeFile)
    }

    /// The file the viewer reads for `photo`, and the byte range in it
    /// (nil: the whole file). Nil when the photo has no image file.
    public static func source(of photo: Photo, embeddedJPEGs: [Range<Int64>]) -> (file: PhotoFile, range: Range<Int64>?)? {
        if let compressed = photo.compressed { return (compressed, nil) }
        // A video clip's picture is the camera's thumbnail of it, when it has one.
        if let clip = photo.clip { return clip.thumbnail.map { ($0, nil) } }
        guard let raw = photo.raw else { return nil }
        return (raw, embeddedJPEGs.last)
    }

    /// Whole files are read up to this size; nothing a camera writes is larger.
    static let maxWholeFile = 512 * 1024 * 1024

    /// The photo's image, upright, no larger than `maxPixelSize` on its long
    /// side (nil: full size). `orientation` is the photo's (its metadata's
    /// `displayOrientation`), used only for a lone ARW's embedded JPEG,
    /// which carries none of its own.
    public static func load(_ photo: Photo, embeddedJPEGs: [Range<Int64>], orientation: Orientation, in folder: URL,
                            using fs: some FileSystem, maxPixelSize: Int?) throws -> CGImage {
        try ImageDecoder.decode(read(photo, embeddedJPEGs: embeddedJPEGs, in: folder, using: fs), maxPixelSize: maxPixelSize,
                                orientation: fallbackOrientation(photo, embeddedJPEGs: embeddedJPEGs, orientation))
    }

    /// The orientation `decode` may apply to what `read` returns: the
    /// photo's for an embedded JPEG; none for a HIF/JPG (its own tag rules,
    /// so a file whose tag was stripped after turning isn't turned twice).
    public static func fallbackOrientation(_ photo: Photo, embeddedJPEGs: [Range<Int64>], _ orientation: Orientation) -> Orientation {
        source(of: photo, embeddedJPEGs: embeddedJPEGs)?.range == nil ? .up : orientation
    }

    /// The bytes `load` decodes: the whole HIF/JPG, or the embedded JPEG's range.
    public static func read(_ photo: Photo, embeddedJPEGs: [Range<Int64>], in folder: URL,
                            using fs: some FileSystem) throws -> Data {
        guard let (file, range) = source(of: photo, embeddedJPEGs: embeddedJPEGs) else {
            throw ImageDecoder.Failure(reason: "no image file")
        }
        let url = file.url(in: folder)
        return if let range {
            try fs.read(url, offset: range.lowerBound, length: range.count)
        } else {
            try fs.read(url, offset: 0, length: maxWholeFile)
        }
    }
}
