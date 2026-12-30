import Foundation
import PhotoXFiles
import PhotoXModel

/// A camera card, or a copy of one: the camera's folders in its `DCIM`.
/// Known by the name `DCIM`, never by the folders' own names alone
/// (`20261224` is one a camera makes and one people give their folders).
public struct CardLayout: Sendable, Equatable {
    /// The camera's folders, as paths in the picked folder, by number, then
    /// name: `DCIM/100MSDCF`, or `100MSDCF` when `DCIM` itself was picked.
    public var folders: [String]
    /// Other folders in `DCIM` (`Keepers`), which aren't shown.
    public var otherFolders: Int
    /// Photos right in `DCIM`, in none of its folders; not shown either.
    public var loosePhotos: Int
    /// `DCIM` itself was picked: what's beside it is out of reach.
    public var isDCIM: Bool

    /// Looks for `DCIM` among `names`, the listing of `root`; `root` may be
    /// it. nil: there's none, or no folder of a camera's in it. Throws when
    /// it's there and can't be listed. Asks what's a folder only of names
    /// that are neither a camera folder's nor a photo's.
    static func find(in root: URL, names: [String], using fs: some FileSystem) throws(FileSystemError) -> CardLayout? {
        var path = "", inside = names
        let isDCIM = isDCIM(root.lastPathComponent)
        if !isDCIM {
            guard let dcim = names.first(where: Self.isDCIM) else { return nil }
            path = dcim
            do throws(FileSystemError) {
                inside = try list(dcim, in: root, using: fs)
            } catch where error.code == ENOTDIR {
                return nil
            }
        }
        let folders = inside.filter(isCameraFolder).sorted(by: before)
        guard !folders.isEmpty else { return nil }
        let base = ShootFolder.url(path, in: root)
        let loose = PhotoGrouping.photos(from: inside.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) })
        let known = Set(loose.flatMap { $0.files.map(\.name) })
        let unknown = inside.filter { !isCameraFolder($0) && !known.contains($0) }
        return CardLayout(folders: folders.map { path.isEmpty ? $0 : path + "/" + $0 }, otherFolders: countFolders(unknown, in: base, using: fs),
                          loosePhotos: loose.count, isDCIM: isDCIM)
    }

    /// How many of `names` in `folder` are folders: a look at each, or for
    /// more than a few one listing that says it, where there is one (a
    /// saved server, where each look is a round trip).
    private static func countFolders(_ names: [String], in folder: URL, using fs: some FileSystem) -> Int {
        if names.count > 4, let entries = try? fs.entries(in: folder) {
            let wanted = Set(names)
            return entries.count { $0.isFolder && wanted.contains($0.fingerprint.name) }
        }
        return names.count { fs.isFolder(folder.appending(path: $0, directoryHint: .isDirectory)) }
    }

    /// The visible names in the subfolder `folder`. An empty first answer is
    /// a known iOS quirk: asked once more.
    static func list(_ folder: String, in root: URL, using fs: some FileSystem) throws(FileSystemError) -> [String] {
        let url = ShootFolder.url(folder, in: root)
        let names = try fs.names(in: url)
        return (names.isEmpty ? try fs.names(in: url) : names).filter(PhotoGrouping.isVisible)
    }

    public static func isDCIM(_ name: String) -> Bool { name.lowercased() == "dcim" }

    /// The DCF standard's folder names: 100 to 999, then five letters,
    /// digits or underscores (`100MSDCF`, `10041224`).
    public static func isCameraFolder(_ name: String) -> Bool {
        let c = Array(name.utf8)
        func digit(_ b: UInt8) -> Bool { (0x30 ... 0x39).contains(b) }
        return c.count == 8 && c[0] != 0x30 && c[..<3].allSatisfy(digit)
            && c[3...].allSatisfy { digit($0) || (0x41 ... 0x5A).contains($0) || (0x61 ... 0x7A).contains($0) || $0 == 0x5F }
    }

    /// A phone's own folders: `100APPLE`, `100ANDRO`, `202612__`.
    static func isPhoneFolder(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map { $0.uppercased() } ?? ""
        return name.hasSuffix("APPLE") || name.hasSuffix("ANDRO") || name.hasSuffix("__") && name.dropLast(2).allSatisfy(\.isNumber)
    }

    private static func before(_ a: String, _ b: String) -> Bool {
        let (x, y) = (a.lowercased(), b.lowercased())
        return x == y ? a < b : x < y   // three digits first: by number
    }
}

/// What a card's shoot is made of, beyond its photos.
public struct CardContents: Sendable, Equatable {
    /// The camera folders with photos, in the shoot's order.
    public var folders: [String] = []
    /// Camera folders, and the videos', that couldn't be listed. What's in
    /// them isn't shown,
    /// and nothing is concluded about them.
    public var unreadable: [String] = []
    /// Camera folders without photos or clips.
    public var empty: [String] = []
    /// The folder with the card's video clips, when it has any.
    public var videos: String?
    /// Other folders in `DCIM`, not shown.
    public var otherFolders = 0
    /// Photos right in `DCIM`, in none of its folders, not shown.
    public var loosePhotos = 0
    /// `DCIM` itself was picked: the card's videos, if any, are out of reach.
    public var isDCIM = false

    public init() {}

    /// Folders the shoot shows no photos of: a change waiting for one there
    /// isn't about a missing photo.
    public var withoutPhotos: [String] { unreadable + empty }
}
