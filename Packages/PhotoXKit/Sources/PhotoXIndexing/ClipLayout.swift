import Foundation
import PhotoXFiles
import PhotoXModel

/// A folder's clips and their side files: in the camera's own folders
/// (`M4ROOT`: `CLIP`, `SUB`, `THMBNL`), or all side by side ("merged"), also
/// beside photos. Told by what's there: the camera's own list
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

    /// The camera's folder of clips inside a folder, and the ones beside it
    /// with their proxies and thumbnails: paths in the picked folder. Not
    /// listed yet: what's settled there is forgotten first (`willRead`).
    public struct Place: Sendable, Equatable {
        public var clips: String
        public var sides: [String]
    }

    /// Looks for the camera's `CLIP` in `root` (`names`: its listing), in
    /// the `M4ROOT` there or in `PRIVATE/M4ROOT`, in any case; beside a
    /// `DCIM` only in those two, as on a card. nil: none. A
    /// folder on the way that can't be read is answered as if `CLIP` were in
    /// it: listing it fails too then, and is said.
    static func place(in root: URL, names: [String], using fs: some FileSystem) -> Place? {
        let isCard = names.contains(where: CardLayout.isDCIM)
        search: for parents in (isCard ? [] : [[]]) + [["M4ROOT"], ["PRIVATE", "M4ROOT"]] {
            var at = "", inside = names
            for (n, parent) in parents.enumerated() {
                guard let found = find(parent, in: inside) else { continue search }
                at = at.isEmpty ? found : at + "/" + found
                do throws(FileSystemError) {
                    inside = try CardLayout.list(at, in: root, using: fs)
                } catch {
                    if error.code == ENOTDIR || error.code == ENOENT { continue search }
                    return Place(clips: ([at] + parents[(n + 1)...] + ["CLIP"]).joined(separator: "/"), sides: [])
                }
            }
            if let place = place(at, names: inside) { return place }
        }
        return nil
    }

    /// `CLIP` among `names`, the listing of the subfolder `folder`, with the
    /// folders beside it.
    static func place(_ folder: String, names: [String]) -> Place? {
        func path(_ name: String) -> String? { find(name, in: names).map { folder.isEmpty ? $0 : folder + "/" + $0 } }
        guard let clips = path("CLIP") else { return nil }
        return Place(clips: clips, sides: ["SUB", "THMBNL"].compactMap(path))
    }

    private static func find(_ name: String, in names: [String]) -> String? {
        names.first { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The photos and clips of one folder: `names`, what's in it. `sides`:
    /// the listings of the folders beside a camera's `CLIP`. Without any
    /// video it's just the photos (`PhotoGrouping`). `hidden`: videos that
    /// aren't shown, as a photo has their name and so their sidecar.
    static func contents(of folder: String, names: [String], sides: [Listing] = []) -> (photos: [Photo], others: Int, hidden: Int) {
        ClipLayout(clips: Listing(folder: folder, names: names), sides: sides).photos()
    }

    /// The sidecar names, lowercased, of the videos among `names` whose name
    /// no photo has.
    static func sidecarNames(ofClipsIn names: [String], besides photos: [Photo]) -> Set<String> {
        let videos = names.compactMap { name -> String? in
            if case .video(let stem)? = ClipFileName(name) { stem.lowercased() + ".xmp" } else { nil }
        }
        return videos.isEmpty ? [] : Set(videos).subtracting(photos.map { $0.stem.lowercased() + ".xmp" })
    }

    /// The clips, in name order, each with its side files by name alone (the
    /// indexer checks a proxy's content), and the folders' photos when they
    /// have any. `others`: visible files that belong to neither.
    private func photos() -> (photos: [Photo], others: Int, hidden: Int) {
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
        return (all, listed - all.reduce(0) { $0 + $1.files.count }, found.keys.count { taken.contains($0) })
    }
}
