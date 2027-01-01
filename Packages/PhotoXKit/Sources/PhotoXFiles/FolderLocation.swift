import Foundation

/// Where a folder lives, for its icon and label (the location chip). Read
/// from the volume; the user never picks it.
public struct FolderLocation: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// A memory card or USB drive (removable, or not the device's own storage).
        case card
        /// A network share (NAS), mounted by the Files app.
        case networkShare
        /// The device's own storage (On My iPad, iCloud Drive's local copy).
        case onDevice
    }

    public var kind: Kind
    /// The volume's name ("Untitled", the share name); for display only.
    public var volumeName: String?

    public init(kind: Kind, volumeName: String? = nil) {
        self.kind = kind
        self.volumeName = volumeName
    }

    /// Classifies the folder's volume (card, SSD, network share), as measured
    /// on device with cards, SSDs and Files-app SMB shares.
    public static func of(_ folder: URL) -> FolderLocation {
        let values = try? URL(fileURLWithPath: folder.path, isDirectory: true).resourceValues(forKeys: keys)
        let kind = kind(values)
        return FolderLocation(kind: kind, volumeName: name(folder, kind, values))
    }

    /// What `kind` reads.
    static let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeNameKey,
                                            .volumeLocalizedNameKey, .volumeURLKey, .volumeUUIDStringKey]

    /// The volume's name for the screen; a card's or drive's is kept for
    /// `FolderName`.
    static func name(_ folder: URL, _ kind: Kind, _ values: URLResourceValues?) -> String? {
        guard kind == .card, let values else { return values?.volumeName }
        return cardName(folder, names: [values.volumeLocalizedName, values.volumeName], id: values.volumeUUIDString, root: values.volume?.path)
    }

    /// `root`: where the volume says it's mounted (nil: it doesn't).
    static func cardName(_ folder: URL, names: [String?], id: String? = nil, root: String?) -> String {
        let name = FolderName.remember(names, id: id, root: root)
        // The card itself, should the volume give its place another way.
        if FolderName.isUnread(folder) { FolderName.remember(names, id: id, root: folder.path) }
        return name
    }

    static func kind(_ values: URLResourceValues?) -> Kind {
        if values?.volumeIsLocal == false { return .networkShare }
        if values?.volumeIsRemovable == true || values?.volumeIsInternal == false { return .card }
        return .onDevice
    }
}
