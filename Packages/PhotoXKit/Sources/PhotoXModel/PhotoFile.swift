import Foundation

/// One file of a photo. A photo is every file sharing a stem; Photo, Shoot
/// and Folder arrive with indexing.
public struct PhotoFile: Sendable, Hashable, Codable {
    /// What a file does for its photo. UI names: "RAW", "HIF/JPG"; never
    /// "preview".
    public enum Role: String, Sendable, Hashable, Codable, CaseIterable {
        /// ARW; DNG only where asked for (the generated demo shoot). A real
        /// folder's DNGs aren't photos: as far as we know, Lightroom keeps a
        /// DNG's ratings inside it and ignores a `.xmp` beside it (invariant
        /// 3, unverified), and PhotoX never writes into an image (invariant 1).
        case raw
        /// HIF/HEIF/HEIC or JPG/JPEG: the camera's compressed image.
        case compressed
        /// `<stem>.xmp`: the only place scores live.
        case sidecar
        /// `<stem>.WAV`, the camera's voice memo.
        case voiceMemo
        /// A video clip's files (`Clip`): only where clips are asked for, so
        /// `init(fileName:)` never says these.
        case video, proxy, clipThumbnail, clipInfo

        /// The role a file name's extension implies (any case), or nil for
        /// files that aren't part of a photo. `dngIsRAW`: `.dng` is a RAW
        /// (the demo shoot only).
        public init?(fileName: String, dngIsRAW: Bool = false) {
            guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return nil }
            switch fileName[fileName.index(after: dot)...].lowercased() {
            case "arw": self = .raw
            case "dng" where dngIsRAW: self = .raw
            case "hif", "heif", "heic", "jpg", "jpeg": self = .compressed
            case "xmp": self = .sidecar
            case "wav": self = .voiceMemo
            default: return nil
            }
        }
    }

    public var fingerprint: FileFingerprint
    public var role: Role
    /// The subfolder of the shoot's folder the file is in, as the volume
    /// spells it (`CLIP`, `Day 1/100MSDCF`); empty for one directly in it.
    public var folder: String

    public init(fingerprint: FileFingerprint, role: Role, folder: String = "") {
        self.fingerprint = fingerprint
        self.role = role
        self.folder = folder
    }

    public var name: String { fingerprint.name }

    /// Where the file is, in the shoot's folder `root`. The only way a
    /// photo's file gets its URL, so none is looked for in the wrong folder.
    public func url(in root: URL) -> URL {
        ShootFolder.url(folder, in: root).appending(path: name, directoryHint: .notDirectory)
    }
}

extension PhotoFile.Role {
    /// One of a photo's images: the RAW or the HIF/JPG.
    public var isImage: Bool { self == .raw || self == .compressed }
    /// What the photo or clip is: an image, or a clip's full video. The
    /// other files only go with it.
    public var isMain: Bool { isImage || self == .video }
}
