import Foundation
import PhotoXFiles
import PhotoXMetadata
import PhotoXModel

/// The names in an export's target.
enum TargetName {
    /// The photo a file belongs to, lowercased: its name without the
    /// extension, and without both in `DSC00001.ARW.xmp`.
    static func stem(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name.lowercased() }
        let stem = name[..<dot]
        if PhotoFile.Role(fileName: name) == .sidecar, PhotoFile.Role(fileName: String(stem))?.isImage == true,
           let inner = stem.lastIndex(of: ".") {
            return stem[..<inner].lowercased()
        }
        return stem.lowercased()
    }
}

/// Whose the files under the exported photos' names in the target are.
public struct TargetOwners: Sendable, Equatable {
    /// IDs of photos whose name another photo has there.
    public var others: Set<String>
    /// Images there that are ours by size and capture time though their
    /// date differs (some drives and shares shift or don't keep it).
    public var same: Set<FileFingerprint>

    public init(others: Set<String> = [], same: Set<FileFingerprint> = []) {
        self.others = others
        self.same = same
    }
}

/// Whether the files under a photo's name in the target are that photo's,
/// or another photo's (two cameras, a counter that started over).
enum TargetPhotos {
    /// `there`: every file in the target with the photo's stem, whatever its
    /// kind. The photo's own when at least one image shows it and none
    /// speaks against it; a lone sidecar, or anything that can't be told, is
    /// another photo's (nil). Every image's capture time is compared, also
    /// when name, size and date match; without one, size and date decide.
    /// `captureTime` reads one from a file in the target. Returns the images
    /// that are the same file under another date.
    static func own(_ item: ExportPlan.Item, there: [FileFingerprint],
                    captureTime: (FileFingerprint) throws(FileSystemError) -> CaptureTime?) throws(FileSystemError) -> Set<FileFingerprint>? {
        var shown = false, shifted: Set<FileFingerprint> = []
        for theirs in there {
            let known = item.images.first { $0.name.lowercased() == theirs.name.lowercased() }
            guard let role = known?.role ?? PhotoFile.Role(fileName: theirs.name), role.isImage else { continue }
            let time = item.captureTime == nil ? nil : try captureTime(theirs)
            if let ours = known?.fingerprint, ours.sameContents(as: theirs) {
                if let a = item.captureTime, let b = time, !same(a, b) { return nil }
            } else {
                // Another date (some drives shift them), size (a cut-off
                // copy, an edited JPG) or kind: only the capture time shows
                // it's this photo, to the sub-second for another size.
                guard let a = item.captureTime, let b = time, same(a, b) else { return nil }
                let exact = a.subsecondDigits != nil && b.subsecondDigits != nil
                if let ours = known?.fingerprint {
                    if ours.size == theirs.size {
                        if exact { shifted.insert(theirs) }
                    } else if !exact {
                        return nil
                    }
                }
            }
            shown = true
        }
        return shown ? shifted : nil
    }

    /// The same moment on the camera's clock, as finely as both have it.
    static func same(_ a: CaptureTime, _ b: CaptureTime) -> Bool {
        a.isSameSecond(as: b) && (a.subsecondDigits == nil || b.subsecondDigits == nil || a.fraction == b.fraction)
    }

    /// A RAW's capture time is this near its start (within 8 KB on every
    /// camera file measured): a small read, since a folder can hold thousands.
    static let rawPrefix = 16 * 1024

    /// Reads capture times from the files in `target` (read only). Not a
    /// photo of the shoot: those the indexer alone reads.
    static func reader(in target: URL, using fs: any FileSystem) -> (FileFingerprint) throws(FileSystemError) -> CaptureTime? {
        { (file) throws(FileSystemError) in
            do throws(FileSystemError) {
                return try read(file.name, in: target, using: fs)
            } catch where error.cantTell {
                return nil
            }
        }
    }

    /// The capture time of `name` in `target`; nil when it holds none.
    static func read(_ name: String, in target: URL, using fs: any FileSystem) throws(FileSystemError) -> CaptureTime? {
        let url = target.appending(path: name, directoryHint: .notDirectory)
        if PhotoFile.Role(fileName: name) == .raw,
           let time = MetadataReader.parse(prefix: try fs.read(url, offset: 0, length: rawPrefix))?.captureTime, time.subsecondDigits != nil {
            return time
        }
        return try MetadataReader.read(url, using: fs)?.captureTime
    }
}

extension FileSystemError {
    /// This one file isn't ours to read, or another app has it locked, so
    /// what it is can't be told; any other error is about the drive or share.
    var cantTell: Bool { code == EACCES || code == EPERM || code == ETXTBSY }
}
