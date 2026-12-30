import Foundation
import PhotoXFiles
import PhotoXModel

/// The folders with photos in and below a folder. Found from names alone:
/// one listing per folder, no photo is looked at.
public struct FolderTree: Sendable, Equatable {
    /// The folders with photos, as paths in the root ("": itself), in order:
    /// the root's own first, then by path, numbers in names as numbers.
    public var folders: [String] = []
    /// How many photos each of them has.
    public var photos: [String: Int] = [:]
    /// Folders that couldn't be listed. Nothing is concluded about them.
    public var unreadable: [String] = []
    /// Why the first of them couldn't be.
    public var failure: FileSystemError?
    /// Folders not looked into: a link back up to one above, or what's in
    /// a folder too deep down.
    public var notFollowed: [String] = []
    /// Folders on another drive mounted inside, left out: ratings are saved
    /// only on the volume of the folder that was opened.
    public var otherVolumes = 0

    public init() {}

    public var total: Int { photos.values.reduce(0, +) }
    /// Photos below the root, not right in it.
    public var deeper: Int { total - (photos[""] ?? 0) }

    /// Folders that never hold a shoot's photos: hidden ones, what NAS and
    /// computers keep for themselves, a camera's video folders (its clips'
    /// thumbnails are JPGs), and apps' packages.
    static func isSkipped(_ name: String) -> Bool {
        if !PhotoGrouping.isVisible(name) { return true }
        let name = name.lowercased()
        if ["@eadir", "#recycle", "#snapshot", "$recycle.bin", "system volume information", "lost+found", "m4root", "avf_info"].contains(name) { return true }
        guard let dot = name.lastIndex(of: ".") else { return false }
        return ["photoslibrary", "photolibrary", "aplibrary", "migratedphotolibrary", "lrdata", "lrlibrary", "lrcat-data", "cocatalog", "cosessiondb",
                "app", "bundle", "fcpbundle"].contains(name[name.index(after: dot)...])
    }

    static func photos(in names: [String], folder: String = "") -> [Photo] {
        PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, folder: folder)
    }

    /// The order of folders: part by part, numbers as numbers (`Day 2`
    /// before `Day 10`), a folder before what's inside it.
    public static func before(_ a: String, _ b: String) -> Bool {
        let (x, y) = (a.split(separator: "/"), b.split(separator: "/"))
        for (p, q) in zip(x, y) where p != q {
            let order = String(p).compare(String(q), options: [.numeric, .caseInsensitive])
            return order == .orderedSame ? p < q : order == .orderedAscending
        }
        return x.count < y.count
    }

    /// Looks through every folder below `root` (`top`: its listing),
    /// `atOnce` listings at a time. Stops only when the task is cancelled:
    /// what it finds is never cut short without a word. `progress`: folders
    /// listed and photos found so far, and those right in `root`.
    static func find(in root: URL, top: FolderListing, using fs: some FileSystem, atOnce: Int = 4,
                     progress: @Sendable (Int, Int, Int) -> Void = { _, _, _ in }) async throws -> FolderTree {
        var tree = FolderTree()
        let own = photos(in: top.names).count
        if own > 0 { tree.photos[""] = own }
        var waiting = subfolders(top, in: ""), listed = 0, total = own
        var names: [String: Set<String>] = ["": Set(top.names.filter(PhotoGrouping.isVisible))]
        try await withThrowingTaskGroup(of: (String, Result<FolderListing, FileSystemError>).self) { group in
            var running = 0
            func add() {
                while running < atOnce, let path = waiting.popLast() {
                    running += 1
                    group.addTask { (path, await BlockingIO.run { list(path, in: root, using: fs) }) }
                }
            }
            add()
            while let (path, result) = try await group.next() {
                try Task.checkCancellation()
                running -= 1
                listed += 1
                switch result {
                case .success(let listing):
                    if let mine = top.device, let its = listing.device, its != mine {
                        tree.otherVolumes += 1
                        break
                    }
                    var inside = subfolders(listing, in: path)
                    let its = Set(listing.names.filter(PhotoGrouping.isVisible))
                    if let above = same(its, path, names), await isLink(path, to: above, its, in: root, using: fs) {
                        tree.notFollowed.append(path)
                        break
                    }
                    if depth(path) == maxDepth, !inside.isEmpty {
                        tree.notFollowed.append(path)
                        inside = []
                    }
                    if !inside.isEmpty { names[path] = its }
                    let count = photos(in: listing.names).count
                    if count > 0 { tree.photos[path] = count }
                    total += count
                    waiting += inside
                case .failure(let error):
                    tree.unreadable.append(path)
                    tree.failure = tree.failure ?? error
                }
                progress(listed, total, own)
                add()
            }
        }
        tree.folders = tree.photos.keys.sorted(by: before)
        tree.unreadable.sort(by: before)
        tree.notFollowed.sort(by: before)
        return tree
    }

    /// Folders in folders this deep aren't followed: a server can show a
    /// link as a plain folder, also one that leads back up.
    static let maxDepth = 16
    private static func depth(_ path: String) -> Int { path.utf8.count { $0 == UInt8(ascii: "/") } + 1 }

    /// The folder above `path` that holds the same names, `its`: `path` may
    /// be a link back to it. `names`: of the folders above.
    private static func same(_ its: Set<String>, _ path: String, _ names: [String: Set<String>]) -> String? {
        var above = Substring(path)
        while let slash = above.lastIndex(of: "/") {
            above = above[..<slash]
            if names[String(above)] == its { return String(above) }
        }
        return names[""] == its ? "" : nil
    }

    /// Whether `path` is the folder `above` once more: its photos would be
    /// there twice, and be written to by two paths. Then the way from
    /// `above` to `path` leads on from `path` to the same names, again and
    /// again. Folders only alike (`2027` and `2027/01`, both with 01, 02 and
    /// 03; `Photos/Photos/Photos`) end somewhere.
    private static func isLink(_ path: String, to above: String, _ its: Set<String>, in root: URL, using fs: some FileSystem) async -> Bool {
        let way = above.isEmpty ? path : String(path.dropFirst(above.count + 1))
        var next = path + "/" + way
        repeat {
            let at = next
            switch await BlockingIO.run({ list(at, in: root, using: fs) }) {
            case .success(let listing):
                if Set(listing.names.filter(PhotoGrouping.isVisible)) != its { return false }
            case .failure(let error):
                // It ends here. Anything else (no answer) says nothing: then
                // it's left out, and said, not perhaps shown twice.
                return error.code != ENOENT && error.code != ENOTDIR
            }
            next += "/" + way
        } while depth(next) <= maxDepth && !Task.isCancelled
        return true
    }

    private static func subfolders(_ listing: FolderListing, in path: String) -> [String] {
        listing.folders.filter { !isSkipped($0) }.map { path.isEmpty ? $0 : path + "/" + $0 }
    }

    /// An empty first answer is a known iOS quirk: asked once more.
    static func list(_ path: String, in root: URL, using fs: some FileSystem) -> Result<FolderListing, FileSystemError> {
        let url = ShootFolder.url(path, in: root)
        do throws(FileSystemError) {
            let listing = try fs.listing(in: url)
            return .success(listing.names.isEmpty ? try fs.listing(in: url) : listing)
        } catch {
            return .failure(error)
        }
    }
}

/// Asked before any photo is read, when what to open isn't clear from the
/// folder that was picked.
public struct FolderQuestion: Sendable, Equatable {
    /// Photos right in the folder, and in its subfolders.
    public var own: Int
    public var deeper: Int
    /// Subfolders with photos.
    public var folders: Int
    /// More than a shoot usually is: `manyPhotos`, `manyFolders`.
    public var isBig: Bool

    /// A starting guess: no measurement on a real NAS yet.
    public static let manyPhotos = 10_000, manyFolders = 100

    init?(_ tree: FolderTree) {
        own = tree.photos[""] ?? 0
        deeper = tree.deeper
        folders = tree.folders.count { !$0.isEmpty }
        isBig = own + deeper > Self.manyPhotos || folders > Self.manyFolders
        // Only subfolders, and not very many: nothing to ask.
        guard deeper > 0, own > 0 || isBig else { return nil }
    }

    public init(own: Int, deeper: Int, folders: Int, isBig: Bool) {
        (self.own, self.deeper, self.folders, self.isBig) = (own, deeper, folders, isBig)
    }
}

public enum FolderChoice: Sendable, Equatable {
    /// Only the photos right in it.
    case thisFolder
    case withSubfolders
    /// Don't open it.
    case cancel
}

/// What a shoot of a folder with subfolders is made of, beyond its photos.
public struct TreeContents: Sendable, Equatable {
    /// The folders with photos, in the shoot's order.
    public var folders: [String] = []
    /// Folders that couldn't be listed: their photos aren't shown.
    public var unreadable: [String] = []
    /// Folders not looked into (`FolderTree.notFollowed`).
    public var notFollowed: [String] = []
    /// Folders on another drive mounted inside, not shown.
    public var otherVolumes = 0

    public init() {}
}
