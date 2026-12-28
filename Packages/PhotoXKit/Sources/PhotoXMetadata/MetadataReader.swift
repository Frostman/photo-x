import Foundation
import PhotoXFiles
import PhotoXModel

/// Reads a photo's EXIF and Sony maker note natively, with as few reads as
/// possible: one read of the file's first `prefixLength` bytes covers a
/// Sony HIF, JPG or ARW. A second read happens only when what's needed lies
/// past that (a HEIF whose EXIF item sits later in the file, or an ARW
/// whose maker note runs past the prefix); never more than two.
/// A photo file's metadata and embedded images, from its first bytes.
public struct PhotoHeader: Sendable, Equatable {
    public var metadata: PhotoMetadata
    /// The camera's small embedded JPEG (about 160×120), if any.
    public var thumbnail: Data?
    /// Every embedded JPEG as file byte ranges, smallest first (for an ARW:
    /// thumbnail, 1616×1080, full size).
    public var embeddedJPEGs: [Range<Int64>]
}

/// Reads a photo's EXIF and Sony maker note natively, with as few reads as
/// possible: one read of the file's first `prefixLength` bytes covers a
/// Sony HIF, JPG or ARW, its embedded thumbnail included. A second read
/// happens only when what's needed lies past that (a HEIF whose EXIF item
/// sits later in the file, an ARW whose maker note runs past the prefix,
/// or a thumbnail outside it); never more than three.
public enum MetadataReader {
    /// Bytes read from the start of every file.
    public static let prefixLength = 256 * 1024
    /// The most a second read may fetch.
    public static let maxExtraRead = 4 * 1024 * 1024
    /// Larger "thumbnails" aren't fetched here.
    public static let maxThumbnail = 512 * 1024

    /// nil when the file has no EXIF PhotoX can read.
    public static func read(_ file: URL, using fs: some FileSystem) throws(FileSystemError) -> PhotoMetadata? {
        try header(file, using: fs, thumbnail: false)?.metadata
    }

    /// Metadata plus the embedded thumbnail. nil when the file has no EXIF.
    /// `prefixLength`: a smaller first read, for a file whose header is known
    /// to be short.
    public static func header(_ file: URL, using fs: some FileSystem, thumbnail wantThumbnail: Bool = true,
                              prefixLength: Int = prefixLength)
        throws(FileSystemError) -> PhotoHeader? {
        var prefix = [UInt8](try fs.read(file, offset: 0, length: prefixLength))
        var found = ImageContainer.locate(in: prefix)
        if case .needsPrefix(let length) = found.location {
            guard length > prefix.count, length <= maxExtraRead, prefix.count == prefixLength else { return nil }
            prefix += [UInt8](try fs.read(file, offset: Int64(prefix.count), length: length - prefix.count))
            found = ImageContainer.locate(in: prefix)
        }
        var parsed: ExifParser.Result
        var tiffStart = 0
        switch found.location {
        case .none, .needsPrefix:
            return nil
        case .tiffFile:
            guard let first = ExifParser.parse(tiff: prefix) else { return nil }
            parsed = first
            if let needed = parsed.bytesNeeded, prefix.count == prefixLength, needed <= maxExtraRead {
                prefix += [UInt8](try fs.read(file, offset: Int64(prefix.count), length: needed - prefix.count))
                if let again = ExifParser.parse(tiff: prefix) { parsed = again }
            }
        case .exif(let offset, let length), .heifExifItem(let offset, let length):
            let bytes: [UInt8]
            if offset + length <= prefix.count {
                bytes = Array(prefix[offset ..< offset + length])
            } else {
                guard length <= maxExtraRead else { return nil }
                bytes = [UInt8](try fs.read(file, offset: Int64(offset), length: length))
            }
            var tiff = bytes
            if case .heifExifItem = found.location {
                guard let block = ImageContainer.tiffBlock(inHEIFItem: bytes) else { return nil }
                tiffStart = offset + (bytes.count - block.count)
                tiff = block
            } else {
                tiffStart = offset
            }
            guard let result = ExifParser.parse(tiff: tiff) else { return nil }
            parsed = result
        }
        parsed.metadata.heifRotation = found.heifRotation

        var ranges = parsed.embeddedJPEGs.map { Int64(tiffStart + $0.lowerBound) ..< Int64(tiffStart + $0.upperBound) }
        if let t = found.heifThumbnail { ranges.append(Int64(t.lowerBound) ..< Int64(t.upperBound)) }
        ranges.sort { $0.count < $1.count }
        var thumbnail: Data?
        if wantThumbnail, let smallest = ranges.first, smallest.count <= maxThumbnail {
            if smallest.upperBound <= Int64(prefix.count) {
                thumbnail = Data(prefix[Int(smallest.lowerBound) ..< Int(smallest.upperBound)])
            } else {
                thumbnail = try fs.read(file, offset: smallest.lowerBound, length: smallest.count)
            }
            // Only a JPEG (FF D8) counts.
            if thumbnail?.starts(with: [0xFF, 0xD8]) != true { thumbnail = nil }
        }
        return PhotoHeader(metadata: parsed.metadata, thumbnail: thumbnail, embeddedJPEGs: ranges)
    }

    /// The metadata in bytes from the start of a file, when they hold all
    /// of it; for callers that already have the bytes.
    public static func parse(prefix: Data) -> PhotoMetadata? {
        let bytes = [UInt8](prefix)
        let found = ImageContainer.locate(in: bytes)
        switch found.location {
        case .none, .needsPrefix:
            return nil
        case .tiffFile:
            return ExifParser.parse(tiff: bytes)?.metadata
        case .exif(let offset, let length), .heifExifItem(let offset, let length):
            guard offset + length <= bytes.count else { return nil }
            var item = Array(bytes[offset ..< offset + length])
            if case .heifExifItem = found.location {
                guard let block = ImageContainer.tiffBlock(inHEIFItem: item) else { return nil }
                item = block
            }
            var metadata = ExifParser.parse(tiff: item)?.metadata
            metadata?.heifRotation = found.heifRotation
            return metadata
        }
    }
}
