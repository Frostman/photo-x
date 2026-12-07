/// One file of a photo. A photo is every file sharing a stem; Photo, Shoot
/// and Folder arrive with indexing.
public struct PhotoFile: Sendable, Hashable, Codable {
    /// What a file does for its photo. UI names: "RAW", "HIF/JPG"; never
    /// "preview".
    public enum Role: String, Sendable, Hashable, Codable, CaseIterable {
        /// ARW.
        case raw
        /// HIF/HEIF/HEIC or JPG/JPEG: the camera's compressed image.
        case compressed
        /// `<stem>.xmp`: the only place scores live.
        case sidecar
        /// `<stem>.WAV`, the camera's voice memo.
        case voiceMemo

        /// The role a file name's extension implies (any case), or nil for
        /// files that aren't part of a photo.
        public init?(fileName: String) {
            guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return nil }
            switch fileName[fileName.index(after: dot)...].lowercased() {
            case "arw": self = .raw
            case "hif", "heif", "heic", "jpg", "jpeg": self = .compressed
            case "xmp": self = .sidecar
            case "wav": self = .voiceMemo
            default: return nil
            }
        }
    }

    public var fingerprint: FileFingerprint
    public var role: Role

    public init(fingerprint: FileFingerprint, role: Role) {
        self.fingerprint = fingerprint
        self.role = role
    }

    public var name: String { fingerprint.name }
}
