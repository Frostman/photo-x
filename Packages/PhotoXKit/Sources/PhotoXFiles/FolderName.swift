import Foundation
import Synchronization

/// What a folder is called on screen: its own name, or for a card or drive
/// itself the name the user gave it in PhotoX, else the volume's. iOS mounts
/// those in a folder named by the volume's ID (`…/0A1B2C3D-…`), which says
/// nothing to anyone. For display only: folders are told apart by their paths
/// and volumes.
public enum FolderName {
    /// A card or drive, as the user can name it. Its ID lasts until the card
    /// is formatted: the camera then writes a new one.
    public struct Card: Sendable, Equatable {
        public var id: String
        /// The volume's own name.
        public var name: String
    }

    private struct State {
        /// The cards and drives seen so far, by where they're mounted. Kept,
        /// so that asking for a name never waits on a volume.
        var mounted: [String: (id: String?, name: String)] = [:]
        /// The user's names, by the volume's ID (`give`).
        var given: [String: String] = [:]
    }
    private static let state = Mutex(State())

    /// A card without a name of its own, as Files calls it.
    static let unnamed = "Untitled"
    /// A card that hasn't been read (it isn't connected any more).
    static let unknown = "Card"
    /// The ID iOS gives every exFAT card without a serial number of its own:
    /// some cameras write none.
    public static let sharedID = "C8BF5026-0077-3F03-AA08-019E0A1DC444"

    public static func of(_ folder: URL) -> String {
        let path = key(folder.path), last = folder.lastPathComponent
        return state.withLock { s in
            if let card = s.mounted[path] { return card.id.flatMap { s.given[$0] } ?? card.name }
            guard isMount(path) else { return last }
            return s.given[last.uppercased()] ?? unknown
        }
    }

    /// The same for a folder's name kept without its place.
    public static func of(name: String) -> String {
        isID(name) ? state.withLock { $0.given[name.uppercased()] } ?? unknown : name
    }

    /// The card or drive `folder` is, or is on; nil: it isn't on one, or the
    /// volume has no ID of its own to keep a name by. Never reads anything.
    public static func card(of folder: URL) -> Card? {
        guard folder.isFileURL else { return nil }
        var path = key(folder.path)
        return state.withLock { s in
            while path.count > 1 {
                if let card = s.mounted[path] { return card.id.map { Card(id: $0, name: card.name) } }
                path = (path as NSString).deletingLastPathComponent
            }
            return nil
        }
    }

    /// Gives the card or drive with this ID the user's name; nil takes it away.
    public static func give(_ name: String?, to id: String) {
        state.withLock { $0.given[id.uppercased()] = name }
    }

    /// Keeps a card or drive just read, and returns what it's called. `root`:
    /// where it's mounted (nil: nowhere known); `names`: the volume's own,
    /// the best first; `id`: the volume's.
    @discardableResult
    public static func remember(_ names: [String?], id: String? = nil, root: String?) -> String {
        let name = shown(names), id = id.map { $0.uppercased() }.flatMap { $0.isEmpty || $0 == sharedID ? nil : $0 }
        return state.withLock { s in
            if let root { s.mounted[key(root)] = (id, name) }
            return id.flatMap { s.given[$0] } ?? name
        }
    }

    /// A card itself that hasn't been remembered.
    static func isUnread(_ folder: URL) -> Bool {
        let path = key(folder.path)
        return isMount(path) && state.withLock { $0.mounted[path] == nil }
    }

    /// The first real name; an ID isn't one.
    public static func shown(_ names: [String?]) -> String {
        names.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty && !isID($0) } ?? unnamed
    }

    static func isID(_ name: String) -> Bool { UUID(uuidString: name) != nil }

    /// Where volumes are mounted by their ID: `…/LiveFiles/<provider>/<ID>`,
    /// or `/Volumes/<ID>`. A folder on a card can be called like an ID.
    private static func isMount(_ path: String) -> Bool {
        guard isID((path as NSString).lastPathComponent) else { return false }
        let above = (path as NSString).deletingLastPathComponent
        return above == "/Volumes" || ((above as NSString).deletingLastPathComponent as NSString).lastPathComponent == "LiveFiles"
    }

    /// `/private/var` and `/var` are the same place.
    private static func key(_ path: String) -> String { FolderDetails.unprivate(FolderDetails.trimmed(path)) }
}
