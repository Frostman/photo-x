import PhotoXModel

/// Photos of a shoot that belong together by folder: a divider in the grid,
/// a pick in the Folders filter. In the shoot's order, one run each.
public struct FolderGroup: Sendable, Equatable, Identifiable {
    /// The folder, as a path in the shoot's ("": the shoot's own).
    public var id: String
    /// Its name on screen, `Day 2 › Sunset`; "" for the shoot's own folder.
    public var title: String
    /// Its photos' positions in the index.
    public var photos: Range<Int>

    /// The groups of a shoot of several folders; empty for one folder. A
    /// card's camera folders are a group each; a card inside a folder of
    /// other things is one, whatever camera folders it has, unless other
    /// folders' photos come between them (each is its own then).
    public static func groups(of index: ShootIndex) -> [FolderGroup] {
        guard index.card != nil || index.tree != nil else { return [] }
        var groups: [FolderGroup] = []
        // Cards inside in one run of photos.
        var runs: [String: Int] = [:], last: String?
        if index.card == nil {
            for photo in index.photos {
                let id = card(of: photo.photo.folder)
                if id != last { runs[id, default: 0] += 1 }
                last = id
            }
        }
        for (i, photo) in index.photos.enumerated() {
            let whole = card(of: photo.photo.folder)
            let id = runs[whole] == 1 ? whole : photo.photo.folder
            if groups.last?.id == id {
                groups[groups.count - 1].photos = groups[groups.count - 1].photos.lowerBound ..< i + 1
            } else {
                groups.append(FolderGroup(id: id, title: title(id), photos: i ..< i + 1))
            }
        }
        return groups
    }

    /// `Card A` for `Card A/DCIM/100MSDCF`; any other folder is itself.
    static func card(of folder: String) -> String {
        let parts = folder.split(separator: "/")
        guard parts.count > 2, CardLayout.isDCIM(String(parts[parts.count - 2])), CardLayout.isCameraFolder(String(parts[parts.count - 1])) else { return folder }
        return parts.dropLast(2).joined(separator: "/")
    }

    /// `DCIM` says nothing: it's left out.
    static func title(_ folder: String) -> String {
        let parts = folder.split(separator: "/"), named = parts.filter { !CardLayout.isDCIM(String($0)) }
        return (named.isEmpty ? parts : named).joined(separator: " › ")
    }
}
