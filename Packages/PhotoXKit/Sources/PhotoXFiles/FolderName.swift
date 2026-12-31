import Foundation
import Synchronization

/// What a folder is called on screen: its own name, or for a card or drive
/// itself the volume's. iOS mounts those in a folder named by the volume's ID
/// (`…/0A1B2C3D-…`), which says nothing to anyone. For display only: folders
/// are told apart by their paths and volumes.
public enum FolderName {
    /// The names of the cards and drives seen so far, by where they're
    /// mounted. Kept, so that asking for a name never waits on a volume.
    private static let volumes = Mutex<[String: String]>([:])

    /// A card without a name of its own, as Files calls it.
    static let unnamed = "Untitled"
    /// A card that hasn't been read (it isn't connected any more).
    static let unknown = "Card"

    public static func of(_ folder: URL) -> String {
        let last = folder.lastPathComponent, path = key(folder.path)
        if let name = volumes.withLock({ $0[path] }) { return name }
        guard isID(last) else { return last }
        // Where volumes are mounted: `…/LiveFiles/<provider>/<volume>`, or
        // `/Volumes/<volume>`. A folder on a card can be called like an ID.
        let above = (path as NSString).deletingLastPathComponent
        let isMount = above == "/Volumes" || ((above as NSString).deletingLastPathComponent as NSString).lastPathComponent == "LiveFiles"
        return isMount ? unknown : last
    }

    /// The same for a folder's name kept without its place.
    public static func of(name: String) -> String { isID(name) ? unknown : name }

    /// Keeps the name of a card or drive just read. `root`: where it's
    /// mounted; `names`: what it's called, the best first.
    public static func remember(_ names: [String?], root: String) {
        let name = shown(names)
        volumes.withLock { $0[key(root)] = name }
    }

    /// The first real name; an ID isn't one.
    public static func shown(_ names: [String?]) -> String {
        names.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty && !isID($0) } ?? unnamed
    }

    static func isID(_ name: String) -> Bool { UUID(uuidString: name) != nil }

    /// `/private/var` and `/var` are the same place.
    private static func key(_ path: String) -> String { FolderDetails.unprivate(FolderDetails.trimmed(path)) }
}
