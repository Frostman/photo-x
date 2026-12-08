import CoreGraphics
import Foundation
import PhotoXFiles
import PhotoXModel

/// Reads and decodes what the viewer shows for a photo: its HIF/JPG, or a
/// lone ARW's largest embedded JPEG (M1 has no RAW decode). The viewer and
/// the Labs benchmarks both go through here, so a benchmark times exactly
/// what the viewer does.
public enum ImageLoader {
    /// The file the viewer reads for `photo`, and the byte range in it
    /// (nil: the whole file). Nil when the photo has no image file.
    public static func source(of photo: Photo, embeddedJPEGs: [Range<Int64>]) -> (file: PhotoFile, range: Range<Int64>?)? {
        if let compressed = photo.compressed { return (compressed, nil) }
        guard let raw = photo.raw else { return nil }
        return (raw, embeddedJPEGs.last)
    }

    /// Whole files are read up to this size; nothing a camera writes is larger.
    static let maxWholeFile = 512 * 1024 * 1024

    /// The photo's image, upright, no larger than `maxPixelSize` on its long
    /// side (nil: full size).
    public static func load(_ photo: Photo, embeddedJPEGs: [Range<Int64>], in folder: URL,
                            using fs: some FileSystem, maxPixelSize: Int?) throws -> CGImage {
        guard let (file, range) = source(of: photo, embeddedJPEGs: embeddedJPEGs) else {
            throw ImageDecoder.Failure(reason: "no image file")
        }
        let url = folder.appending(path: file.name)
        let data = if let range {
            try fs.read(url, offset: range.lowerBound, length: range.count)
        } else {
            try fs.read(url, offset: 0, length: maxWholeFile)
        }
        return try ImageDecoder.decode(data, maxPixelSize: maxPixelSize)
    }
}
