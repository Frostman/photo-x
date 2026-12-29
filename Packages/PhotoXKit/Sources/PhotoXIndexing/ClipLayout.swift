import Foundation
import PhotoXFiles
import PhotoXModel

/// Where a folder of videos keeps its clips and their side files: in the
/// camera's own folders (`M4ROOT`: `CLIP`, `SUB`, `THMBNL`), or all side by
/// side ("merged"). Told apart by what's there: the camera's own list
/// (`MEDIAPRO.XML`) can be missing or out of date, so it's never read.
public struct ClipLayout: Sendable, Equatable {
    /// One folder that was listed: its path in the picked folder (empty: the
    /// folder itself) and the names in it.
    public struct Listing: Sendable, Equatable {
        public var folder: String
        public var names: [String]

        public init(folder: String, names: [String]) {
            self.folder = folder
            self.names = names
        }
    }

    /// The folder with the clips; their sidecars go there too.
    public var clips: Listing
    /// Folders with their proxies and thumbnails (none for a merged folder,
    /// where they're beside the clips).
    public var sides: [Listing]

    /// Looks for clips in `root`: right in it, in its `CLIP`, or in the
    /// `M4ROOT` (or `PRIVATE/M4ROOT`) inside it. nil: no clips. Throws only
    /// when `root` itself can't be listed. `names`: its listing, when the
    /// caller has it.
    public static func find(in root: URL, names: [String]? = nil, using fs: some FileSystem) throws(FileSystemError) -> ClipLayout? {
        let top: [String]
        if let names { top = names } else { top = try fs.names(in: root) }
        let visible = top.filter(PhotoGrouping.isVisible)
        if hasClips(visible) { return ClipLayout(clips: Listing(folder: "", names: visible), sides: []) }
        if let here = cameraFolders("", names: visible, in: root, using: fs) { return here }
        for path in [["M4ROOT"], ["PRIVATE", "M4ROOT"]] {
            guard let (folder, names) = open(path, from: visible, in: root, using: fs) else { continue }
            if let there = cameraFolders(folder, names: names, in: root, using: fs) { return there }
        }
        return nil
    }

    /// How many clips the camera's own folders in `root` hold (`names`: its
    /// listing); 0 when there are none, or they can't be read. Lists only
    /// the way to `CLIP`.
    static func count(in root: URL, names: [String], using fs: some FileSystem) -> Int {
        for path in [["CLIP"], ["M4ROOT", "CLIP"], ["PRIVATE", "M4ROOT", "CLIP"]] {
            guard let (_, clips) = open(path, from: names, in: root, using: fs) else { continue }
            let stems = Set(clips.compactMap { if case .video(let stem)? = ClipFileName($0) { stem.lowercased() } else { nil } })
            let own = stems.count { stem in ClipFileName.proxied(by: stem).map { !stems.contains($0) } ?? true }
            if own > 0 { return own }
        }
        return 0
    }

    /// `CLIP` with clips in it, and the folders beside it, in the subfolder
    /// `folder` that lists `names`.
    private static func cameraFolders(_ folder: String, names: [String], in root: URL, using fs: some FileSystem) -> ClipLayout? {
        guard let clips = listing(of: "CLIP", from: names, under: folder, in: root, using: fs), hasClips(clips.names) else { return nil }
        let sides = ["SUB", "THMBNL"].compactMap { listing(of: $0, from: names, under: folder, in: root, using: fs) }
        return ClipLayout(clips: clips, sides: sides)
    }

    /// Follows `path` down from `names`, whatever its case on the volume.
    private static func open(_ path: [String], from names: [String], in root: URL, using fs: some FileSystem) -> (String, [String])? {
        var folder = "", names = names
        for part in path {
            guard let next = listing(of: part, from: names, under: folder, in: root, using: fs) else { return nil }
            (folder, names) = (next.folder, next.names)
        }
        return (folder, names)
    }

    /// The folder `name` (any case) among `names`, listed. nil when it isn't
    /// there, isn't a folder, or can't be read.
    private static func listing(of name: String, from names: [String], under folder: String, in root: URL,
                                using fs: some FileSystem) -> Listing? {
        guard let found = names.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let path = folder.isEmpty ? found : folder + "/" + found
        let url = ShootFolder.url(path, in: root)
        guard var inside = try? fs.names(in: url) else { return nil }
        // An empty first listing is a known iOS quirk: list once more.
        if inside.isEmpty { inside = (try? fs.names(in: url)) ?? [] }
        return Listing(folder: path, names: inside.filter(PhotoGrouping.isVisible))
    }

    /// This layout with the clips' folder listed afresh (as it was when it
    /// can't be, or has no clips now). Only for one inside the picked
    /// folder: that one's settled changes were forgotten before its listing.
    func listedAgain(in root: URL, using fs: some FileSystem) -> ClipLayout {
        guard let now = try? fs.names(in: ShootFolder.url(clips.folder, in: root)).filter(PhotoGrouping.isVisible), Self.hasClips(now) else { return self }
        return ClipLayout(clips: Listing(folder: clips.folder, names: now), sides: sides)
    }

    /// The sidecar names, lowercased, of the videos among `names` whose name
    /// no photo has.
    static func sidecarNames(ofClipsIn names: [String], besides photos: [Photo]) -> Set<String> {
        let videos = names.compactMap { name -> String? in
            if case .video(let stem)? = ClipFileName(name) { stem.lowercased() + ".xmp" } else { nil }
        }
        return videos.isEmpty ? [] : Set(videos).subtracting(photos.map { $0.stem.lowercased() + ".xmp" })
    }

    private static func hasClips(_ names: [String]) -> Bool {
        names.contains { if case .video? = ClipFileName($0) { true } else { false } }
    }

    /// The clips, in name order, each with its side files by name alone (the
    /// indexer checks a proxy's content), and the folders' photos when they
    /// have any. `others`: visible files that belong to neither.
    func photos() -> (photos: [Photo], others: Int) {
        func file(_ name: String, _ role: PhotoFile.Role, _ folder: String) -> PhotoFile {
            PhotoFile(fingerprint: FileFingerprint(name: name, size: 0, modificationTimeNanos: 0), role: role, folder: folder)
        }
        // Every video beside the clips; proxies of clips there aren't clips.
        var stems: [String: (stem: String, name: String)] = [:]
        for name in clips.names.sorted() {
            if case .video(let stem)? = ClipFileName(name), stems[stem.lowercased()] == nil { stems[stem.lowercased()] = (stem, name) }
        }
        let videos = stems
        for (key, video) in videos {
            if let clip = ClipFileName.proxied(by: video.stem), videos[clip.lowercased()] != nil { stems[key] = nil }
        }
        var found: [String: Clip] = [:]
        for (key, video) in stems { found[key] = Clip(main: file(video.name, .video, clips.folder)) }
        var sidecars: [String: PhotoFile] = [:]
        var used = Set<String>()
        for listing in [clips] + sides {
            for name in listing.names.sorted() {
                func take(_ clip: String, _ slot: WritableKeyPath<Clip, PhotoFile?>, _ role: PhotoFile.Role) {
                    guard found[clip.lowercased()] != nil, found[clip.lowercased()]![keyPath: slot] == nil else { return }
                    found[clip.lowercased()]![keyPath: slot] = file(name, role, listing.folder)
                    used.insert(listing.folder + "/" + name)
                }
                switch ClipFileName(name) {
                case .video(let stem)?:
                    if let clip = ClipFileName.proxied(by: stem) { take(clip, \.proxy, .proxy) }
                case .thumbnail(let clip)?: take(clip, \.thumbnail, .clipThumbnail)
                case .info(let clip)?: take(clip, \.info, .clipInfo)
                case nil:
                    // A sidecar only where it's written: beside the clip.
                    guard listing == clips, let dot = name.lastIndex(of: "."), name[dot...].lowercased() == ".xmp" else { continue }
                    let stem = name[..<dot].lowercased()
                    if found[stem] != nil, sidecars[stem] == nil {
                        sidecars[stem] = file(name, .sidecar, listing.folder)
                        used.insert(listing.folder + "/" + name)
                    }
                }
            }
        }
        // Photos beside the clips. One with a clip's name would share its
        // sidecar: the photo is shown, the clip counts as another file.
        let rest = clips.names.filter { !used.contains(clips.folder + "/" + $0) }
        let claimed = Set(sidecars.map { $0.value.name })
        let photos = PhotoGrouping.photos(from: (rest + claimed).map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) },
                                          folder: clips.folder)
        var all = photos
        let taken = Set(photos.map { $0.stem.lowercased() })
        for (key, clip) in found where !taken.contains(key) {
            all.append(Photo(stem: stems[key]!.stem, sidecar: sidecars[key], clip: clip))
        }
        all.sort { a, b in
            let (x, y) = (a.stem.lowercased(), b.stem.lowercased())
            return x == y ? a.id < b.id : x < y
        }
        let listed = clips.names.count + sides.reduce(0) { $0 + $1.names.count }
        return (all, listed - all.reduce(0) { $0 + $1.files.count })
    }
}
