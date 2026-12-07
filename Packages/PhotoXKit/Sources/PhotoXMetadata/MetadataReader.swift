import Foundation
import PhotoXFiles
import PhotoXModel

/// Reads a photo's EXIF and Sony maker note natively, with as few reads as
/// possible: one read of the file's first `prefixLength` bytes covers a
/// Sony HIF, JPG or ARW. A second read happens only when what's needed lies
/// past that (a HEIF whose EXIF item sits later in the file, or an ARW
/// whose maker note runs past the prefix); never more than two.
public enum MetadataReader {
    /// Bytes read from the start of every file.
    public static let prefixLength = 256 * 1024
    /// The most a second read may fetch.
    public static let maxExtraRead = 4 * 1024 * 1024

    /// nil when the file has no EXIF PhotoX can read.
    public static func read(_ file: URL, using fs: some FileSystem) throws(FileSystemError) -> PhotoMetadata? {
        let prefix = [UInt8](try fs.read(file, offset: 0, length: prefixLength))
        let found = ImageContainer.locate(in: prefix)
        switch found.location {
        case .none:
            return nil
        case .needsPrefix(let length):
            guard length > prefix.count, length <= maxExtraRead, prefix.count == prefixLength else { return nil }
            let rest = [UInt8](try fs.read(file, offset: Int64(prefix.count), length: length - prefix.count))
            return metadata(fromPrefix: prefix + rest)
        case .tiffFile:
            guard var result = ExifParser.parse(tiff: prefix) else { return nil }
            if let needed = result.bytesNeeded, prefix.count == prefixLength, needed <= maxExtraRead {
                let rest = [UInt8](try fs.read(file, offset: Int64(prefix.count), length: needed - prefix.count))
                if let again = ExifParser.parse(tiff: prefix + rest) { result = again }
            }
            return result.metadata
        case .exif(let offset, let length), .heifExifItem(let offset, let length):
            let bytes: [UInt8]
            if offset + length <= prefix.count {
                bytes = Array(prefix[offset ..< offset + length])
            } else {
                guard length <= maxExtraRead else { return nil }
                bytes = [UInt8](try fs.read(file, offset: Int64(offset), length: length))
            }
            return metadata(from: bytes, at: found)
        }
    }

    private static func metadata(from bytes: [UInt8], at found: ImageContainer.Found) -> PhotoMetadata? {
        let tiff: [UInt8]?
        if case .heifExifItem = found.location {
            tiff = ImageContainer.tiffBlock(inHEIFItem: bytes)
        } else {
            tiff = bytes
        }
        guard let tiff, var metadata = ExifParser.parse(tiff: tiff)?.metadata else { return nil }
        metadata.heifRotation = found.heifRotation
        return metadata
    }

    /// The metadata in bytes from the start of a file, when they hold all
    /// of it; for callers that already have the bytes.
    public static func parse(prefix: Data) -> PhotoMetadata? {
        metadata(fromPrefix: [UInt8](prefix))
    }

    private static func metadata(fromPrefix prefix: [UInt8]) -> PhotoMetadata? {
        let found = ImageContainer.locate(in: prefix)
        switch found.location {
        case .none, .needsPrefix:
            return nil
        case .tiffFile:
            return ExifParser.parse(tiff: prefix)?.metadata
        case .exif(let offset, let length), .heifExifItem(let offset, let length):
            guard offset + length <= prefix.count else { return nil }
            return metadata(from: Array(prefix[offset ..< offset + length]), at: found)
        }
    }
}
