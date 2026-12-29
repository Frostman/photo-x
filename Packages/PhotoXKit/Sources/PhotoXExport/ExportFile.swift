import Foundation
import PhotoXFiles
import PhotoXModel

/// A file an export copies: the original it's read from, and what it's
/// called in the target. Everything that compares with the target goes by
/// `name`; only `url(in:)` leads to the original, which never changes.
public struct ExportFile: Sendable, Hashable {
    /// The original, in the shoot.
    public let source: PhotoFile
    /// Its name in the target.
    public let name: String

    public init(_ source: PhotoFile, name: String? = nil) {
        self.source = source
        self.name = name ?? source.name
    }

    public var role: PhotoFile.Role { source.role }

    /// The original's size and date, under its name in the target.
    public var fingerprint: FileFingerprint {
        FileFingerprint(name: name, size: source.fingerprint.size, modificationTimeNanos: source.fingerprint.modificationTimeNanos)
    }

    /// Where the original is, in the shoot's folder `root`.
    func url(in root: URL) -> URL { source.url(in: root) }

    /// The file under another name for its whole photo: `stem`, the photo's
    /// own, gives way to `new`; what follows it (the extension, a clip's
    /// `S03.MP4`) stays as the camera wrote it. nil when its name doesn't
    /// start with the photo's: then the photo can't be renamed as one.
    func renamed(_ stem: String, to new: String) -> ExportFile? {
        let own = source.name
        guard own.lowercased().hasPrefix(stem.lowercased()) else { return nil }
        return ExportFile(source, name: new + own.dropFirst(stem.count))
    }
}
