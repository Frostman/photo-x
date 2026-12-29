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

    public func name(_ photo: Photo) -> String { name(photo.stem, in: photo.folder) }

    /// The photo `stem` in the subfolder `folder`.
    public func name(_ stem: String, in folder: String) -> String {
        prefixes[folder].map { $0 + "/" + stem } ?? stem
    }

    private static func last(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
}
