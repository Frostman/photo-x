/// One capture: every file sharing a stem (ARW, HIF/JPG, the sidecar, the
/// camera's voice memo). A lone ARW or HIF/JPG is still a photo.
public struct Photo: Sendable, Hashable, Identifiable {
    /// The stem as the photo's image file spells it (`DSC00001`).
    public var stem: String { didSet { id = stem.lowercased() } }
    public var raw: PhotoFile?
    /// HIF/HEIF/HEIC, else JPG. When both exist the HIF wins, as on the Mac.
    public var compressed: PhotoFile?
    /// The existing sidecar, under its name on disk (any case).
    public var sidecar: PhotoFile?
    public var voiceMemo: PhotoFile?
    /// Files of this photo PhotoX doesn't use: a JPG next to a HIF, or a
    /// sidecar named `<stem>.ARW.xmp`.
    public var ignored: [PhotoFile]

    public init(stem: String, raw: PhotoFile? = nil, compressed: PhotoFile? = nil, sidecar: PhotoFile? = nil,
                voiceMemo: PhotoFile? = nil, ignored: [PhotoFile] = []) {
        self.stem = stem
        id = stem.lowercased()
        self.raw = raw
        self.compressed = compressed
        self.sidecar = sidecar
        self.voiceMemo = voiceMemo
        self.ignored = ignored
    }

    /// Stems match ignoring case, so this is unique within a folder. Kept,
    /// not recomputed: the app looks photos up by it all the time.
    public private(set) var id: String

    /// The file metadata and thumbnails come from: HIF/JPG, else the ARW.
    public var mainImage: PhotoFile? { compressed ?? raw }

    /// The sidecar's file name: the existing one, or `<stem>.xmp`.
    public var sidecarName: String { sidecar?.name ?? stem + ".xmp" }
}
