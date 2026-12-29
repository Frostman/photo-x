import CryptoKit
import Foundation
import PhotoXFiles
import PhotoXModel

/// What's read of a clip while indexing.
public struct ClipHeader: Sendable, Equatable {
    /// Camera, lens, start time, and the first frame's exposure.
    public var metadata: PhotoMetadata
    public var info: ClipInfo
}

/// Reads a clip's index and the camera's description from its MP4: three
/// small reads, never the pictures.
public enum ClipReader {
    /// nil when `file` isn't an MP4 PhotoX understands. `info`: the clip's
    /// `M01.XML`, read only when the MP4 holds no description of its own.
    /// The start time comes from the description alone: other places write
    /// the same moment in another form, and unsaved scores are matched by it.
    public static func header(_ file: URL, size: Int64, info: URL? = nil, using fs: some FileSystem) throws(FileSystemError) -> ClipHeader? {
        guard let movie = try MovieFile.read(file, size: size, using: fs), let video = movie.video, video.seconds <= MovieFile.longest else { return nil }
        var described = movie.description.flatMap(ClipDescription.init)
        let ownID = described?.clipID != nil
        if described == nil, let info {
            described = (try? fs.read(info, offset: 0, length: maxDescription)).flatMap(ClipDescription.init)
        }
        var metadata = PhotoMetadata()
        metadata.make = described?.make
        metadata.model = described?.model
        metadata.lensModel = described?.lens
        metadata.captureTime = described?.captureTime
        let pixels = video.width > 0 && video.height > 0 ? PixelSize(width: video.width, height: video.height) : nil
        metadata.pixelSize = pixels
        var clip = ClipInfo(duration: video.seconds, frameRate: video.rate ?? described?.formatRate,
                            captureFrameRate: described?.captureRate, pixelSize: pixels, codec: video.format,
                            bitDepth: video.bitDepth, chroma: video.chroma, sound: movie.sound?.format,
                            gamma: described?.gamma, primaries: described?.primaries,
                            clipID: described?.clipID.map(digest))
        clip.idInFile = ownID
        // The first frame's record. Not worth failing the clip for.
        if let places = movie.frameData?.places, let at = places.offset(of: 0), places.size <= maxRecord,
           let bytes = try? fs.read(file, offset: at, length: places.size), let first = FrameData([UInt8](bytes)) {
            metadata.exposure = first.exposure
            clip.focusDistance = first.focusDistance
        }
        return ClipHeader(metadata: metadata, info: clip)
    }

    /// Only the recording's ID (`ClipInfo.clipID`): what tells whether
    /// a proxy is this clip's.
    public static func clipID(_ file: URL, size: Int64, using fs: some FileSystem) throws(FileSystemError) -> String? {
        try identity(file, size: size, using: fs)?.clipID
    }

    /// What the MP4 itself says it's a recording of: its ID, and when it
    /// started (to the second). Two small reads; nil when it says nothing.
    public static func identity(_ file: URL, size: Int64, using fs: some FileSystem) throws(FileSystemError) -> (clipID: String?, captureTime: CaptureTime?)? {
        try MovieFile.read(file, size: size, using: fs)?.description.flatMap(ClipDescription.init).map { ($0.clipID.map(digest), $0.captureTime) }
    }

    static let maxDescription = 1 << 20
    static let maxRecord = 1 << 18

    static func digest(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
