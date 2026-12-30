/// What a shoot's photos are called on screen. In a shoot of several camera
/// folders the folder's number goes in front, `100/DSC08871` for the photo
/// in `100MSDCF`: for every photo, so a name never changes its form from one
/// to the next. Only ever text: photos are told apart by `Photo.id`.
public struct ShootNames: Sendable, Equatable {
    /// What goes in front, by `Photo.folder`.
    private let prefixes: [String: String]

    /// One folder: the camera's name alone.
    public static let plain = ShootNames(cameraFolders: [])

    /// `cameraFolders`: the shoot's camera folders, as paths in its folder
    /// (`DCIM/100MSDCF`). With one there's nothing to tell apart. Two with
    /// the same number (cards merged by hand): whole folder names for all.
    public init(cameraFolders: [String]) {
        guard cameraFolders.count > 1 else {
            prefixes = [:]
            return
        }
        let numbers = Set(cameraFolders.map { Self.last($0).prefix(3) })
        let short = numbers.count == cameraFolders.count
        prefixes = Dictionary(cameraFolders.map { ($0, short ? String(Self.last($0).prefix(3)) : Self.last($0)) }, uniquingKeysWith: { a, _ in a })
    }

    /// `folders`: a shoot's folders at any depth, as paths in its own. The
    /// last folder goes in front, with as much of the path before it as it
    /// takes to tell it from the others (`Day 2/Cam A`); nothing for photos
    /// right in the shoot's folder. `DCIM` says nothing: it's left out.
    public init(folders: [String]) {
        var parts = Dictionary(folders.map { ($0, $0.split(separator: "/").map(String.init).filter { $0.lowercased() != "dcim" }) }, uniquingKeysWith: { a, _ in a })
        // Unless it's all that tells two apart (`A` and `A/DCIM`).
        let same = Dictionary(grouping: parts.keys, by: { parts[$0]! }).values.filter { $0.count > 1 }.joined()
        for folder in same { parts[folder] = folder.split(separator: "/").map(String.init) }
        // How many folders end in each run of parts.
        var ends: [[String]: Int] = [:]
        for its in parts.values { for n in 0 ..< its.count { ends[Array(its[n...]), default: 0] += 1 } }
        prefixes = parts.compactMapValues { its in
            guard !its.isEmpty else { return nil }
            let from = its.indices.last { ends[Array(its[$0...])] == 1 } ?? 0
            return its[from...].joined(separator: "/")
        }
    }

    public func name(_ photo: Photo) -> String { name(photo.stem, in: photo.folder) }

    /// The photo `stem` in the subfolder `folder`.
    public func name(_ stem: String, in folder: String) -> String {
        prefixes[folder].map { $0 + "/" + stem } ?? stem
    }

    private static func last(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
}
