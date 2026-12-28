import Foundation

/// One capture: every file sharing a stem (ARW, HIF/JPG, the sidecar, the
/// camera's voice memo). A lone ARW or HIF/JPG is still a photo.
public struct Photo: Sendable, Hashable, Identifiable {
    /// The stem as the photo's image file spells it (`DSC00001`).
    public var stem: String { didSet { id = Self.id(folder: folder, stem: stem) } }
    /// The subfolder of the shoot's folder its main file is in, and so its
    /// sidecar (`PhotoFile.folder`); empty for one directly in it.
    public let folder: String
    public var raw: PhotoFile?
    /// HIF/HEIF/HEIC, else JPG. When both exist the HIF wins, as on the Mac.
    public var compressed: PhotoFile?
    /// The existing sidecar, under its name on disk (any case).
    public var sidecar: PhotoFile?
    public var voiceMemo: PhotoFile?
    /// Set when this is a video clip, not a photo: then there's no RAW or
    /// HIF/JPG. Scores, sidecar and place in the shoot work the same.
    public let clip: Clip?
    /// Files of this photo PhotoX doesn't use: a JPG next to a HIF, or a
    /// sidecar named `<stem>.ARW.xmp`.
    public var ignored: [PhotoFile]

    public init(stem: String, raw: PhotoFile? = nil, compressed: PhotoFile? = nil, sidecar: PhotoFile? = nil,
                voiceMemo: PhotoFile? = nil, ignored: [PhotoFile] = [], clip: Clip? = nil) {
        self.stem = stem
        folder = (raw ?? compressed ?? clip?.main)?.folder ?? ""
        id = Self.id(folder: folder, stem: stem)
        self.raw = raw
        self.compressed = compressed
        self.sidecar = sidecar
        self.voiceMemo = voiceMemo
        self.ignored = ignored
        self.clip = clip
    }

    /// Stems match ignoring case, so this is unique within a folder; a
    /// photo in a subfolder has it in front, in the volume's case (a server
    /// can hold both `A` and `a`). Kept, not recomputed: the app looks
    /// photos up by it all the time.
    public private(set) var id: String

    /// The ID of the photo `stem` in the subfolder `folder`.
    public static func id(folder: String, stem: String) -> String {
        folder.isEmpty ? stem.lowercased() : folder + "/" + stem.lowercased()
    }

    /// The file metadata and thumbnails come from: HIF/JPG, else the ARW.
    public var mainImage: PhotoFile? { compressed ?? raw }

    /// The file that identifies the photo: the RAW, else the HIF/JPG, else
    /// the clip's full video. A sidecar is written only while this one is
    /// still what was indexed.
    public var mainFile: PhotoFile? { raw ?? compressed ?? clip?.main }

    /// Every file of it, used or not.
    public var files: [PhotoFile] {
        [raw, compressed].compactMap { $0 } + (clip?.files ?? []) + [sidecar, voiceMemo].compactMap { $0 } + ignored
    }

    /// The sidecar's file name: the existing one, or `<stem>.xmp`.
    public var sidecarName: String { sidecar?.name ?? stem + ".xmp" }

    /// Where the sidecar is, or goes: next to the main file.
    public func sidecarURL(in root: URL) -> URL {
        ShootFolder.url(folder, in: root).appending(path: sidecarName, directoryHint: .notDirectory)
    }
}
