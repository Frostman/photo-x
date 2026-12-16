import Foundation
import PhotoXModel

/// The volume a folder lives on: a card's or drive's volume UUID, or for a
/// network share without one, its mount source. Taken when a shoot is
/// opened; every sidecar write checks the folder is still on it, so a card
/// swapped for another at the same path is never written to.
public struct VolumeIdentity: Sendable, Hashable, Codable {
    /// A network share's mount source: `//user@server/share` (macOS style)
    /// or `scheme://[user@]server/share` (what the iOS Files app's SMB
    /// client reports), never a device (`diskN…`). As measured on device.
    public static func isShareSource(_ source: String) -> Bool {
        let parts = source.hasPrefix("//")
            ? source.dropFirst(2).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            : (source.range(of: "://").map { source[$0.upperBound...] } ?? "")
                .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let authority = String(parts[0])
        let host = authority.split(separator: "@").last.map(String.init) ?? authority
        if host.range(of: #"^disk[0-9]+(s[0-9]+)*$"#, options: .regularExpression) != nil { return false }
        if source.hasPrefix("//") { return true }
        let scheme = source.prefix { $0 != ":" }.lowercased()
        return ["smb", "cifs", "afp", "nfs"].contains(scheme) || authority.contains("@")
    }

    public enum Kind: String, Sendable, Hashable, Codable {
        case volumeUUID
        case shareSource
    }

    public var kind: Kind
    /// Never shown or logged: a share's source names the server.
    public var value: String

    public init(kind: Kind, value: String) {
        self.kind = kind
        self.value = value
    }
}

/// The only names the write side touches (CLAUDE.md invariant 5): a
/// sidecar `<stem>.xmp` (any case) and that sidecar's own temp file
/// `.<stem>.xmp.photox-next`. Every other name is refused with `EPERM`.
public enum SidecarName {
    public static let tempSuffix = ".photox-next"

    /// `.<sidecar>.photox-next`, in the same folder.
    public static func temp(for sidecar: String) -> String { "." + sidecar + tempSuffix }

    public static func isSidecar(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.contains("/") && name.lowercased().hasSuffix(".xmp") && name.count > 4
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    public static func isTemp(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(tempSuffix) else { return false }
        return isSidecar(String(name.dropFirst().dropLast(tempSuffix.count)))
    }

    public static func isWritable(_ name: String) -> Bool { isSidecar(name) || isTemp(name) }
}

/// How a flush went: `F_FULLFSYNC` asks the card to commit its own cache;
/// where that isn't supported, plain `fsync` is used instead.
public enum SyncLevel: Sendable, Equatable {
    case full
    case fsyncOnly
}

/// A folder opened for sidecar writes, after its volume was checked. Every
/// operation goes through the open folder, never a path, and only on
/// `SidecarName.isWritable` names. Used by one writer at a time. Errors are
/// `FileSystemError`s (test doubles may throw others, e.g. a simulated kill).
public protocol SidecarFolder: AnyObject {
    /// The file's bytes, asking the system to skip its cache (`F_NOCACHE`,
    /// advisory); nil only when there's no
    /// such file. Any other failure throws, so a sidecar that can't be read
    /// is never mistaken for a missing one.
    func read(_ name: String) throws -> Data?
    func exists(_ name: String) throws -> Bool
    /// Creates `name` only if absent (`EEXIST` otherwise), writes `contents`
    /// and flushes it to the device.
    func createNew(_ name: String, contents: Data) throws -> SyncLevel
    /// Renames within this folder. With `replacing: false` an existing `to`
    /// fails with `EEXIST`; volumes that can't rename exclusively fail with
    /// another errno (callers then check and rename).
    func rename(_ from: String, to: String, replacing: Bool) throws
    /// Removes a temp file (`SidecarName.isTemp`); any other name is `EPERM`.
    func remove(_ name: String) throws
    /// Flushes the folder itself, so a rename is on the device.
    func sync() throws -> SyncLevel
    /// Size and modification time of `name` in this folder (any plain file
    /// name: the photo's own image file too), nil when there's no such
    /// file. Strictly read-only: one attribute lookup on the open folder,
    /// nothing opened or changed. Before each write it tells whether the
    /// photo is still the one the folder showed (CLAUDE.md invariant 5).
    func fingerprint(of name: String) throws -> FileFingerprint?
}

/// The write side of the file system. Only the sidecar writer uses it.
public protocol SidecarFileSystem: FileSystem {
    /// The folder's volume, or nil when it has none PhotoX can recognise
    /// (then nothing in it is written).
    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity?

    /// Opens `folder`, checks it's on `volume` (`FileSystemError` with
    /// operation `.volume` otherwise), runs `body`, and closes it.
    func withFolder<T>(_ folder: URL, on volume: VolumeIdentity,
                       _ body: (any SidecarFolder) throws -> T) throws -> T
}

extension FileSystemError {
    /// The folder isn't on the volume the shoot was opened on.
    public static func wrongVolume(_ folder: URL) -> FileSystemError {
        FileSystemError(.volume, name: folder.lastPathComponent, code: ENODEV)
    }

    /// A write-side call on a name it may not touch.
    static func notASidecar(_ operation: Operation, _ name: String) -> FileSystemError {
        FileSystemError(operation, name: name, code: EPERM)
    }
}
