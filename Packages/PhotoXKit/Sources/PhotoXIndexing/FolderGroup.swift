import PhotoXModel

/// Photos of a shoot that belong together by folder: a divider in the grid,
/// a pick in the Folders filter.
public struct FolderGroup: Sendable, Equatable, Identifiable {
    /// The folder, as a path in the shoot's ("": the shoot's own).
    public var id: String
    /// Its name on screen, `Day 2 › Sunset`; "" for the shoot's own folder.
    public var title: String
    /// How many photos and video clips it has, and how many are clips.
    public var count: Int
    public var clips: Int
    /// The position of its first one in the index.
    public var first: Int
    /// Its positions in the index, one run: only while the index is in its
    /// folders' order (`ShootIndex.ordered(byFolder:)`; a folder with
    /// subfolders always is).
    public var photos: Range<Int> { first ..< first + count }

    /// The groups of a shoot of several folders, in the folders' order;
    /// empty for one folder. A card's camera folders are a group each, then
    /// its videos; a card inside a folder of other things is one.
    public static func groups(of index: ShootIndex) -> [FolderGroup] {
        guard index.card != nil || index.tree != nil else { return [] }
        var groups: [String: FolderGroup] = [:], order: [String] = []
        for (i, photo) in index.photos.enumerated() {
            let id = id(of: photo.photo.folder, in: index), clip = photo.photo.clip != nil ? 1 : 0
            if groups[id] == nil {
                order.append(id)
                groups[id] = FolderGroup(id: id, title: title(id), count: 0, clips: 0, first: i)
            }
            groups[id]!.count += 1
            groups[id]!.clips += clip
        }
        if let card = index.card { order = (card.folders + [card.videos].compactMap(\.self)).filter { groups[$0] != nil } }
        return order.map { groups[$0]! }
    }

    /// The group of the photos in `folder`.
    public static func id(of folder: String, in index: ShootIndex) -> String { index.card != nil ? folder : card(of: folder) }

    /// `Card A` for `Card A/DCIM/100MSDCF` and `Card A/M4ROOT/CLIP`; any
    /// other folder is itself.
    static func card(of folder: String) -> String {
        let parts = folder.split(separator: "/").map(String.init)
        guard parts.count > 2 else { return folder }
        let (last, above) = (parts[parts.count - 1], parts[parts.count - 2])
        if CardLayout.isDCIM(above), CardLayout.isCameraFolder(last) { return parts.dropLast(2).joined(separator: "/") }
        guard isClips(last, in: above) else { return folder }
        let rest = parts.dropLast(2)
        let card = rest.last?.lowercased() == "private" ? rest.dropLast() : rest
        return card.isEmpty ? folder : card.joined(separator: "/")
    }

    private static func isClips(_ name: String, in above: String) -> Bool { name.lowercased() == "clip" && above.lowercased() == "m4root" }

    /// The order of a shoot's folders: by group, so a group's are together,
    /// then by path.
    static func before(_ a: String, _ b: String) -> Bool {
        let (x, y) = (card(of: a), card(of: b))
        return x == y ? FolderTree.before(a, b) : FolderTree.before(x, y)
    }

    /// `DCIM` says nothing: it's left out. A camera's folder of clips is
    /// "Videos".
    static func title(_ folder: String) -> String {
        var parts = folder.split(separator: "/").map(String.init)
        if parts.count > 1, isClips(parts[parts.count - 1], in: parts[parts.count - 2]) {
            parts.removeLast(2)
            if parts.last?.lowercased() == "private" { parts.removeLast() }
            parts.append("Videos")
        }
        let named = parts.filter { !CardLayout.isDCIM($0) }
        return (named.isEmpty ? parts : named).joined(separator: " › ")
    }
}
