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

/// Which exported photo or clip a file in the target belongs to, by its
/// name: a clip's side files (`C0001S03.MP4`, `C0001T01.JPG`,
/// `C0001M01.XML`), and anything else under those names (`C0001T01.xmp`,
/// another photo's `C0001T01.ARW`), go with it while that clip is exported:
/// ours would land beside them. Otherwise a `…T01.JPG` is somebody's photo.
struct TargetNames: Sendable {
    /// Every item's key, and those of clips.
    private let keys: Set<String>
    private let clips: Set<String>

    init(_ items: [ExportPlan.Item]) {
        keys = Set(items.map(\.key))
        clips = Set(items.filter(\.isClip).map(\.key))
    }

    /// `TargetName.stem`, or the exported clip it's a side file of.
    func stem(_ name: String) -> String {
        let stem = TargetName.stem(name)
        guard !clips.isEmpty else { return stem }
        // `C0001.MP4.xmp`, as some apps name a sidecar; a video that isn't
        // exported keeps its own.
        if PhotoFile.Role(fileName: name) == .sidecar, case .video(let video)? = ClipFileName(String(name.dropLast(4))),
           let clip = clip(video.lowercased()) { return clip }
        return clip(stem) ?? stem
    }

    /// The exported clip with this stem, or with a side file of it.
    private func clip(_ stem: String) -> String? {
        if keys.contains(stem) { return clips.contains(stem) ? stem : nil }
        return ClipFileName.clip(ofSide: stem).flatMap { clips.contains($0) ? $0 : nil }
    }

    /// The exported clip `name` is a proxy, thumbnail or description of; nil
    /// for any other file, and for one that's an exported photo or clip itself.
    func side(_ name: String) -> String? {
        guard !clips.isEmpty, !keys.contains(TargetName.stem(name)) else { return nil }
        let clip: String? = switch ClipFileName(name) {
        case .thumbnail(let clip)?, .info(let clip)?: clip
        case .video(let stem)?: ClipFileName.proxied(by: stem)
        case nil: nil
        }
        return clip.map { $0.lowercased() }.flatMap { clips.contains($0) ? $0 : nil }
    }

    /// Whether what's in `name` tells whose it is: an image of an exported
    /// photo, a video of an exported clip.
    func tells(_ name: String) -> Bool {
        let key = stem(name)
        guard keys.contains(key) else { return false }
        if clips.contains(key) { return if case .video? = ClipFileName(name) { true } else { false } }
        return PhotoFile.Role(fileName: name)?.isImage == true
    }
}

/// What a file in the target says it is.
struct FileIdentity: Sendable, Equatable {
    var captureTime: CaptureTime?
    var clipID: String?
}

/// Whose the files under the exported photos' names in the target are.
public struct TargetOwners: Sendable, Equatable {
    /// IDs of photos whose name another photo has there.
    public var others: Set<String>
    /// Images there that are ours by size and capture time though their
    /// date differs (some drives and shares shift or don't keep it).
    public var same: Set<FileFingerprint>
    /// Photos that are there under a name, as far as can be told; `certain`:
    /// those by milliseconds, or the clip's ID.
    public var own: Set<String>
    public var certain: Set<String>
    /// Those of which a file of the same name, size and date is there.
    public var copied: Set<String>

    /// `others`, `own`, `certain`: `ExportPlan.Item.claim`.
    public init(others: Set<String> = [], same: Set<FileFingerprint> = [], own: Set<String> = [], certain: Set<String> = [], copied: Set<String> = []) {
        self.others = others
        self.same = same
        self.own = own
        self.certain = certain
        self.copied = copied
    }
}

/// Whether the files under a photo's name in the target are that photo's,
/// or another photo's (two cameras, a counter that started over).
enum TargetPhotos {
    /// The files there are the photo's.
    struct Own {
        var same: Set<FileFingerprint>
        var certain: Bool
        /// An image there has our name, size and date.
        var copied: Bool
    }

    /// `there`: every file in the target with the photo's stem, whatever its
    /// kind. The photo's own when at least one image shows it and none
    /// speaks against it; a lone sidecar, or anything that can't be told, is
    /// another photo's (nil). Every image's capture time is compared, also
    /// when name, size and date match; without one, size and date decide.
    /// `identity` reads it from a file in the target. Returns the images
    /// that are the same file under another date, and whether it's the
    /// photo for certain.
    static func own(_ item: ExportPlan.Item, there: [FileFingerprint], names: TargetNames,
                    identity: (FileFingerprint) throws(FileSystemError) -> FileIdentity?) throws(FileSystemError) -> Own? {
        if item.isClip { return try ownClip(item, there: there, names: names, identity: identity) }
        var shown = false, certain = false, copied = false, shifted: Set<FileFingerprint> = []
        for theirs in there {
            let known = item.images.first { $0.name.lowercased() == theirs.name.lowercased() }
            guard let role = known?.role ?? PhotoFile.Role(fileName: theirs.name), role.isImage else { continue }
            let time = item.captureTime == nil ? nil : try identity(theirs)?.captureTime
            if let ours = known?.fingerprint, ours.sameContents(as: theirs) {
                if let a = item.captureTime, let b = time, !same(a, b) { return nil }
                copied = true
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
            if let a = item.captureTime, let b = time, a.subsecondDigits != nil, b.subsecondDigits != nil { certain = true }
        }
        return shown ? Own(same: shifted, certain: certain, copied: copied) : nil
    }

    /// The same for a clip: the full video there decides. The ID the camera
    /// writes into it, when both have one; else the same size with the same
    /// date or start time (whole seconds). A photo under the name, or side
    /// files alone, are another's. Once the ID shows it's this clip, its
    /// side files of the same size are the same files too, whatever their
    /// date (a proxy by its own ID).
    private static func ownClip(_ item: ExportPlan.Item, there: [FileFingerprint], names: TargetNames,
                                identity: (FileFingerprint) throws(FileSystemError) -> FileIdentity?) throws(FileSystemError) -> Own? {
        guard let ours = item.images.first?.fingerprint else { return nil }
        var shown = false, proven = false, copied = false, shifted: Set<FileFingerprint> = []
        for theirs in there where names.side(theirs.name) == nil {
            guard case .video? = ClipFileName(theirs.name) else {
                if PhotoFile.Role(fileName: theirs.name)?.isImage == true { return nil }
                continue
            }
            let id = try identity(theirs)
            if let a = item.clipID, let b = id?.clipID {
                guard a == b else { return nil }
                proven = true
                if ours.size == theirs.size, !ours.sameContents(as: theirs) { shifted.insert(theirs) }
            } else {
                let sameTime: Bool? = item.captureTime.flatMap { a in (id?.captureTime).map { same(a, $0) } }
                guard ours.size == theirs.size, sameTime ?? ours.sameContents(as: theirs) else { return nil }
            }
            shown = true
            if ours.sameContents(as: theirs) { copied = true }
        }
        guard shown else { return nil }
        for theirs in there where proven && names.side(theirs.name) != nil {
            guard let ours = item.files.first(where: { $0.name.lowercased() == theirs.name.lowercased() }),
                  ours.fingerprint.size == theirs.size, !ours.fingerprint.sameContents(as: theirs) else { continue }
            if ours.role == .proxy { guard try identity(theirs)?.clipID == item.clipID else { continue } }
            shifted.insert(theirs)
        }
        return Own(same: shifted, certain: proven, copied: copied)
    }

    /// The same moment on the camera's clock, as finely as both have it.
    static func same(_ a: CaptureTime, _ b: CaptureTime) -> Bool {
        a.isSameSecond(as: b) && (a.subsecondDigits == nil || b.subsecondDigits == nil || a.fraction == b.fraction)
    }

    /// A RAW's capture time is this near its start (within 8 KB on every
    /// camera file measured): a small read, since a folder can hold thousands.
    static let rawPrefix = 16 * 1024

    /// Reads what the files in `target` are (read only). Not a photo of the
    /// shoot: those the indexer alone reads.
    static func reader(in target: URL, using fs: any FileSystem) -> (FileFingerprint) throws(FileSystemError) -> FileIdentity? {
        { (file) throws(FileSystemError) in
            do throws(FileSystemError) {
                return try read(file, in: target, using: fs)
            } catch where error.cantTell {
                return nil
            }
        }
    }

    /// The capture time in `file` in `target`, and of a video the clip's ID;
    /// nil when it holds none.
    static func read(_ file: FileFingerprint, in target: URL, using fs: any FileSystem) throws(FileSystemError) -> FileIdentity? {
        let url = target.appending(path: file.name, directoryHint: .notDirectory)
        if case .video? = ClipFileName(file.name) {
            return try ClipReader.identity(url, size: file.size, using: fs).map { FileIdentity(captureTime: $0.captureTime, clipID: $0.clipID) }
        }
        if PhotoFile.Role(fileName: file.name) == .raw,
           let time = MetadataReader.parse(prefix: try fs.read(url, offset: 0, length: rawPrefix))?.captureTime, time.subsecondDigits != nil {
            return FileIdentity(captureTime: time)
        }
        return try MetadataReader.read(url, using: fs)?.captureTime.map { FileIdentity(captureTime: $0) }
    }
}

extension FileSystemError {
    /// This one file isn't ours to read, or another app has it locked, so
    /// what it is can't be told; any other error is about the drive or share.
    var cantTell: Bool { code == EACCES || code == EPERM || code == ETXTBSY }
}
