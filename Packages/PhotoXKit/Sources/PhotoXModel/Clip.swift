/// A video clip's files. Sony names them after the clip: `C0001.MP4`, its
/// proxy `C0001S03.MP4` (a small copy of the whole clip), the camera's
/// thumbnail `C0001T01.JPG` and its description `C0001M01.XML`.
public struct Clip: Sendable, Hashable {
    public var main: PhotoFile
    /// Checked to be this clip's by its content, not only its name.
    public var proxy: PhotoFile?
    public var thumbnail: PhotoFile?
    public var info: PhotoFile?

    public init(main: PhotoFile, proxy: PhotoFile? = nil, thumbnail: PhotoFile? = nil, info: PhotoFile? = nil) {
        self.main = main
        self.proxy = proxy
        self.thumbnail = thumbnail
        self.info = info
    }

    /// The clip's own files, the main one first.
    public var files: [PhotoFile] { [main, proxy, thumbnail, info].compactMap { $0 } }
}

/// What a clip file's name says it is.
public enum ClipFileName: Sendable, Equatable {
    /// `<clip>.MP4`: a clip, or (`<clip>S03.MP4`) a proxy when that clip is there.
    case video(stem: String)
    /// `<clip>T01.JPG` of `clip`.
    case thumbnail(clip: String)
    /// `<clip>M01.XML` of `clip`.
    case info(clip: String)

    public init?(_ name: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let stem = String(name[..<dot])
        switch name[name.index(after: dot)...].lowercased() {
        case "mp4": self = .video(stem: stem)
        case "jpg":
            guard let clip = Self.base(of: stem, letter: "t") else { return nil }
            self = .thumbnail(clip: clip)
        case "xml":
            guard let clip = Self.base(of: stem, letter: "m") else { return nil }
            self = .info(clip: clip)
        default: return nil
        }
    }

    /// The clip `stem` would be a proxy of (`C0001` for `C0001S03`).
    public static func proxied(by stem: String) -> String? { base(of: stem, letter: "s") }

    /// The clip whose side file (proxy, thumbnail or description) has the
    /// name `stem`, whatever its extension.
    public static func clip(ofSide stem: String) -> String? {
        ["s", "t", "m"].lazy.compactMap { base(of: stem, letter: $0) }.first
    }

    /// `stem` without a side file's ending: `letter` and two digits.
    private static func base(of stem: String, letter: Character) -> String? {
        let end = stem.suffix(3)
        guard stem.count > 3, end.first.map({ $0.lowercased() == String(letter) }) == true,
              end.dropFirst().allSatisfy({ ("0" ... "9").contains($0) }) else { return nil }
        return String(stem.dropLast(3))
    }
}

/// What PhotoX reads about a clip beyond `PhotoMetadata` (which holds its
/// camera, lens, start time and first frame's exposure).
public struct ClipInfo: Sendable, Hashable, Codable {
    /// Seconds.
    public var duration: Double
    /// Pictures a second as it plays.
    public var frameRate: Double?
    /// Pictures a second as recorded: more than `frameRate` in slow motion.
    public var captureFrameRate: Double?
    /// The picture's pixels.
    public var pixelSize: PixelSize?
    /// The video sample format's code (`hvc1`, `avc1`).
    public var codec: String?
    /// 8 or 10, and 420 or 422, where the file says.
    public var bitDepth: Int?
    public var chroma: Int?
    /// The sound sample format's code (`twos`: uncompressed; `mp4a`: AAC).
    public var sound: String?
    /// The camera's name for the picture's gamma and colours (`rec709`,
    /// `s-log3-cine`).
    public var gamma: String?
    public var primaries: String?
    /// Focus distance at the first frame in metres, from the lens's
    /// position; infinity when focused there.
    public var focusDistance: Double?
    /// Names the recording, the same for a clip and its proxy, as a digest:
    /// the ID in the file has the camera's in it.
    public var clipID: String?
    /// The MP4 itself holds the ID (else it's from the camera's XML beside it).
    public var idInFile = false

    public init(duration: Double, frameRate: Double? = nil, captureFrameRate: Double? = nil, pixelSize: PixelSize? = nil,
                codec: String? = nil, bitDepth: Int? = nil, chroma: Int? = nil, sound: String? = nil,
                gamma: String? = nil, primaries: String? = nil, focusDistance: Double? = nil, clipID: String? = nil) {
        self.duration = duration
        self.frameRate = frameRate
        self.captureFrameRate = captureFrameRate
        self.pixelSize = pixelSize
        self.codec = codec
        self.bitDepth = bitDepth
        self.chroma = chroma
        self.sound = sound
        self.gamma = gamma
        self.primaries = primaries
        self.focusDistance = focusDistance
        self.clipID = clipID
    }

    /// How many times slower than real it plays (5 for 119.88p played at
    /// 23.976p); nil when it plays in real time.
    public var slowdown: Double? {
        guard let frameRate, let captureFrameRate, frameRate > 0, captureFrameRate / frameRate > 1.05 else { return nil }
        return captureFrameRate / frameRate
    }
}
