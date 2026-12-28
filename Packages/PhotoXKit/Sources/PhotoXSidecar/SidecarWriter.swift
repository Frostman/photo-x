import Foundation
import PhotoXFiles
import PhotoXModel

/// Where a photo's sidecar is: the folder, the volume the shoot was opened
/// on, and the sidecar's file name (the existing one, in its case, or
/// `<stem>.xmp` for a new one).
///
/// Two locations are the same sidecar when their volume, name and folder
/// identity (`FolderKey`) match, even if the folder's URL differs: the Files
/// app mounts a share under a mount ID that changes when it reconnects, so
/// the same folder comes back under another path. `folder` is the path it
/// was known by; the write queue writes at the path the folder was last
/// opened at.
public struct SidecarLocation: Sendable, Hashable, Codable {
    public var folder: URL
    public var volume: VolumeIdentity
    public var sidecarName: String

    public init(folder: URL, volume: VolumeIdentity, sidecarName: String) {
        self.folder = folder
        self.volume = volume
        self.sidecarName = sidecarName
    }

    /// `<stem>.xmp` in `folder`, for a photo with no sidecar yet.
    public init(folder: URL, volume: VolumeIdentity, stem: String) {
        self.init(folder: folder, volume: volume, sidecarName: stem + ".xmp")
    }

    public var tempName: String { SidecarName.temp(for: sidecarName) }

    /// A folder on a volume, whatever path it's mounted at now.
    public struct FolderKey: Sendable, Hashable {
        public var volume: VolumeIdentity
        /// The path inside the share for a share the Files app mounted,
        /// else the folder's URL without a last "/": a folder picked itself
        /// and the same one built from its parent differ in that.
        public var identity: String
    }

    public var folderKey: FolderKey { Self.folderKey(folder, volume) }

    public static func folderKey(_ folder: URL, _ volume: VolumeIdentity) -> FolderKey {
        FolderKey(volume: volume, identity: identity(of: folder))
    }

    private static func identity(of folder: URL) -> String {
        if let inside = insideShareMount(folder.path) { return "share:" + inside }
        var text = folder.absoluteString
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        return "url:" + text
    }

    public static func == (a: SidecarLocation, b: SidecarLocation) -> Bool {
        a.sidecarName == b.sidecarName && a.folderKey == b.folderKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sidecarName)
        hasher.combine(folderKey)
    }

    /// Whether `a` and `b` are the same folder (for two locations on the
    /// same volume: the caller compares the volumes).
    public static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        a == b || identity(of: a) == identity(of: b)
    }

    /// `/<share>/<path>` of a folder on a share the Files app mounted
    /// (`…/LiveFiles/com.apple.filesystems.smbclientd/<mount ID>/<share>/…`),
    /// nil for anything else.
    static func insideShareMount(_ path: String) -> String? {
        let marker = "/LiveFiles/com.apple.filesystems.smbclientd/"
        guard let start = path.range(of: marker) else { return nil }
        let rest = path[start.upperBound...]
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        var inside = String(rest[slash...])
        while inside.count > 1, inside.hasSuffix("/") { inside.removeLast() }
        return inside.count > 1 ? inside : nil
    }
}

/// The temp file of an interrupted write, found next to a sidecar.
public struct LeftoverTemp: Sendable, Equatable {
    public var tempName: String
    /// What the interrupted write would have stored; nil when the temp file
    /// is empty or doesn't parse (the write died before it was complete).
    public var intended: SidecarFields?
    /// What the sidecar holds now; nil when it can't be read or parsed
    /// (empty when there is none: see `sidecarMissing`).
    public var onDisk: SidecarFields?
    /// There's no sidecar at all.
    public var sidecarMissing = false

    /// The temp file is a whole sidecar and there's no sidecar: it may be
    /// the sidecar's only copy (a rename-over that removed the old one
    /// first, cut off), or a first save cut off before its rename. It's
    /// restored, not applied (`SidecarWriter.restoreLeftover`), and a
    /// Discard says what it removes.
    public var isOnlyCopy: Bool { sidecarMissing && intended != nil }
}

/// What `SidecarWriter.restoreLeftover` did.
public enum LeftoverRestore: Sendable, Equatable {
    /// The temp file is the sidecar now, holding these fields (read back).
    case restored(SidecarFields)
    /// Not done: the temp file isn't the one the user was shown, a sidecar
    /// appeared, or it's gone (nil). Nothing changed.
    case notAsShown(LeftoverTemp?)
}

public enum SidecarWriteResult: Sendable, Equatable {
    /// Written, flushed and read back.
    case written(SidecarFields, sync: SyncLevel)
    /// The sidecar already held the intended values.
    case unchanged(SidecarFields)
    /// The sidecar no longer holds what the app showed; nothing written.
    case changedElsewhere(onDisk: SidecarFields)
    /// An interrupted write's temp file is in the way; nothing written
    /// until the user applies or discards it.
    case leftover(LeftoverTemp)
}

public enum SidecarWriteError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The edit can't be made safely (the sidecar doesn't parse, or is
    /// written in a form the editor won't touch). Retrying won't help.
    case refused(String)
    /// The folder is gone or on another volume (card pulled or swapped).
    case wrongVolume
    /// A read, write, rename or flush failed.
    case io(FileSystemError)
    /// The sidecar read back different bytes from those written.
    case readBackMismatch
    /// The photo's image file isn't the one the folder showed (another
    /// size or modification time: reshot or replaced), is gone, or
    /// couldn't be identified: nothing written. Opening the folder again
    /// checks it.
    case notTheSamePhoto
    /// The rename happened, but the folder flush or read-back failed: the
    /// new sidecar may be on disk.
    case notConfirmed(FileSystemError)

    public var isRetryable: Bool {
        switch self {
        case .io(let e): !Self.permanentErrnos.contains(e.code)
        case .readBackMismatch, .notConfirmed: true
        case .refused, .wrongVolume, .notTheSamePhoto: false
        }
    }

    /// Errors a retry can't fix: a locked or full card, no permission; a
    /// server that refused the sign-in or has no password to sign in with
    /// (retrying could lock the account; the user signs in, then retries).
    static let permanentErrnos: Set<Int32> = [EROFS, ENOSPC, EDQUOT, EACCES, EPERM, EFBIG, ENAMETOOLONG, ENOTDIR, ELOOP,
                                              EAUTH, ENEEDAUTH]

    public var description: String {
        switch self {
        case .refused(let reason): "not written: \(reason)"
        case .wrongVolume: "the folder is gone or on a different card"
        case .io(let e): "\(e)"
        case .readBackMismatch: "written, but it read back differently"
        case .notTheSamePhoto: "not written: this photo’s file changed since the folder was opened, or couldn’t be read"
        case .notConfirmed(let e): "written, but not confirmed on disk (\(e))"
        }
    }
}

/// The only code in PhotoXKit that changes anything next to photos
/// (CLAUDE.md invariant 5). It creates or replaces `<stem>.xmp`, through a
/// temp file `.<stem>.xmp.photox-next` in the same folder, and removes that
/// temp file only when it created it in the same call, when it's empty and
/// this write's own earlier attempt created it (`removeEmptyTemp`), or when
/// the user chose Apply or Discard for a leftover one (`SidecarWriteQueue`).
/// A leftover that's the sidecar's only copy is renamed into place when the
/// user chooses Restore (`restoreLeftover`), never over a sidecar.
///
/// One write: open the folder and check its volume; refuse if an earlier
/// write's temp file is there (unless it's that empty one); read the
/// sidecar fresh; plan the edit (`SidecarEditor`); create the temp file
/// exclusively and flush it; rename it over the sidecar (for a new sidecar,
/// never over a file that appeared meanwhile); flush the folder; read back
/// and compare.
public enum SidecarWriter {
    /// Throws `SidecarWriteError` (test doubles may throw others).
    /// `mainFile`: the photo's image file as indexing found it; when given,
    /// nothing is written unless it's still there with that size and
    /// modification time, give or take 2 s (`notTheSamePhoto`).
    /// `removeEmptyTemp`: this write's earlier attempt got no reply creating
    /// its temp file (a NAS timed out: it may have made it, empty);
    /// an empty temp found now is that one, and is removed.
    public static func write(_ intent: SidecarIntent, expected: SidecarFields, at location: SidecarLocation,
                             using fs: some SidecarFileSystem, now: Date = .now,
                             mainFile: FileFingerprint? = nil, removeEmptyTemp: Bool = false) throws -> SidecarWriteResult {
        guard SidecarName.isSidecar(location.sidecarName) else { throw SidecarWriteError.refused("not a sidecar name") }
        return try inFolder(location, fs) { folder in
            if let mainFile {
                // Still the photo the folder showed? One read-only lookup. A
                // reshot or replaced frame differs in size or modification
                // time (beyond the 2 s a share may round or drift by). A time
                // shifted further by a remount (FAT time zones) only holds
                // the write too: reopening the folder sorts it out.
                let now = try folder.fingerprint(of: mainFile.name)
                guard let now, now.sameContents(as: mainFile) else {
                    throw SidecarWriteError.notTheSamePhoto
                }
            }
            let name = location.sidecarName
            let temp = location.tempName
            if try folder.exists(temp) {
                let contents = try folder.read(temp)
                // Gone meanwhile: nothing to report. Empty, from this write's
                // own create that was cut off: nothing to show or apply, so
                // it's removed and the write goes on (CLAUDE.md, invariant
                // 5). Anything else is the user's to see first.
                if let contents {
                    guard removeEmptyTemp, contents.isEmpty else { return .leftover(try leftover(folder, location)) }
                    try folder.remove(temp)
                }
            }
            let original = try folder.read(name)
            let outcome: SidecarEditor.Outcome
            do {
                outcome = try SidecarEditor.plan(onDisk: original, expected: expected, intent: intent, now: now)
            } catch let refusal as SidecarEditor.Refusal {
                throw SidecarWriteError.refused(refusal.description)
            }
            switch outcome {
            case .changedElsewhere(let onDisk):
                return .changedElsewhere(onDisk: onDisk)
            case .unchanged:
                // An earlier attempt may have renamed but failed to flush the
                // folder: flush it now, and fail if that fails.
                _ = try folder.sync()
                let current = try original.map { try SidecarEditor.read($0) } ?? .empty
                return .unchanged(current)
            case .write(let data):
                let target = intent.applied(to: expected)
                do {
                    _ = try folder.createNew(temp, contents: data)
                } catch let e as FileSystemError where e.operation == .create && e.code == EEXIST {
                    return .leftover(try leftover(folder, location))
                } catch let e as FileSystemError {
                    if e.operation != .create { removeOwnTemp(folder, temp) }
                    throw e
                }
                do {
                    if original != nil {
                        try folder.rename(temp, to: name, replacing: true)
                    } else if let appeared = try renameNew(folder, temp, name) {
                        removeOwnTemp(folder, temp)
                        return .changedElsewhere(onDisk: appeared)
                    }
                } catch let e as FileSystemError {
                    removeOwnTemp(folder, temp)
                    throw e
                }
                // Renamed: from here a failure means "may be on disk".
                let level: SyncLevel
                let back: Data?
                do {
                    level = try folder.sync()
                    back = try folder.read(name)
                } catch let e as FileSystemError {
                    throw SidecarWriteError.notConfirmed(e)
                }
                guard back == data else { throw SidecarWriteError.readBackMismatch }
                return .written(target, sync: level)
            }
        }
    }

    /// The leftover temp file next to the sidecar, if any. Read-only.
    public static func leftover(at location: SidecarLocation, using fs: some SidecarFileSystem) throws -> LeftoverTemp? {
        try inFolder(location, fs) { folder in
            try folder.exists(location.tempName) ? try leftover(folder, location) : nil
        }
    }

    /// What the sidecar holds now (empty when there is none). Read-only.
    public static func fields(at location: SidecarLocation, using fs: some SidecarFileSystem) throws -> SidecarFields {
        try inFolder(location, fs) { folder in
            guard let data = try folder.read(location.sidecarName) else { return .empty }
            do {
                return try SidecarEditor.read(data)
            } catch let refusal as SidecarEditor.Refusal {
                throw SidecarWriteError.refused(refusal.description)
            }
        }
    }

    /// The user chose to restore a leftover that's the sidecar's only copy
    /// (`LeftoverTemp.isOnlyCopy`), as shown (`shown`, its fields): renames
    /// it into place as the sidecar, only while there's still no sidecar
    /// (never replacing one; checked first where the volume can't rename
    /// exclusively), flushes the folder and reads it back. `mainFile`: as
    /// `write`'s, the photo must still be the one the folder showed.
    public static func restoreLeftover(at location: SidecarLocation, shown: SidecarFields,
                                       using fs: some SidecarFileSystem,
                                       mainFile: FileFingerprint? = nil) throws -> LeftoverRestore {
        guard SidecarName.isSidecar(location.sidecarName) else { throw SidecarWriteError.refused("not a sidecar name") }
        return try inFolder(location, fs) { folder in
            if let mainFile {
                let now = try folder.fingerprint(of: mainFile.name)
                guard let now, now.sameContents(as: mainFile) else { throw SidecarWriteError.notTheSamePhoto }
            }
            guard try folder.exists(location.tempName) else { return .notAsShown(nil) }
            let now = try leftover(folder, location)
            guard now.isOnlyCopy, now.intended == shown else { return .notAsShown(now) }
            if try renameNew(folder, location.tempName, location.sidecarName) != nil {
                // A sidecar appeared meanwhile: left as it is, the temp too.
                return .notAsShown(try leftover(folder, location))
            }
            // Renamed: from here a failure may leave it in place (the
            // queue treats finding it later as its own restore).
            let data: Data?
            do {
                _ = try folder.sync()
                data = try folder.read(location.sidecarName)
            } catch let e as FileSystemError {
                throw SidecarWriteError.notConfirmed(e)
            }
            guard let data, let back = try? SidecarEditor.read(data), back == shown else {
                throw SidecarWriteError.readBackMismatch
            }
            return .restored(back)
        }
    }

    /// The user chose Discard: removes the leftover temp file, nothing else.
    public static func discardLeftover(at location: SidecarLocation, using fs: some SidecarFileSystem) throws {
        try inFolder(location, fs) { folder in
            guard try folder.exists(location.tempName) else { return }
            try folder.remove(location.tempName)
        }
    }

    // MARK: Helpers

    /// Opens the folder on its volume and maps file-system errors.
    private static func inFolder<T>(_ location: SidecarLocation, _ fs: some SidecarFileSystem,
                                    _ body: (any SidecarFolder) throws -> T) throws -> T {
        do {
            return try fs.withFolder(location.folder, on: location.volume, body)
        } catch let e as FileSystemError where e.operation == .volume || (e.operation == .open && e.code == ENOENT) {
            throw SidecarWriteError.wrongVolume
        } catch let e as FileSystemError {
            throw SidecarWriteError.io(e)
        }
    }

    /// Renames a new sidecar into place without replacing one that appeared
    /// meanwhile. Returns that file's fields when one did (nothing renamed).
    private static func renameNew(_ folder: any SidecarFolder, _ temp: String, _ name: String) throws -> SidecarFields? {
        do {
            try folder.rename(temp, to: name, replacing: false)
            return nil
        } catch let e as FileSystemError where e.code == EEXIST {
            return try appearedFields(folder, name)
        } catch let e as FileSystemError where e.operation == .rename && (e.code == ENOTSUP || e.code == EINVAL) {
            // The volume can't rename exclusively: check, then rename.
            if try folder.exists(name) { return try appearedFields(folder, name) }
            try folder.rename(temp, to: name, replacing: true)
            return nil
        }
    }

    private static func appearedFields(_ folder: any SidecarFolder, _ name: String) throws -> SidecarFields {
        guard let data = try folder.read(name) else { return .empty }
        return (try? SidecarEditor.read(data)) ?? SidecarFields(rating: "?", label: "?")
    }

    private static func leftover(_ folder: any SidecarFolder, _ location: SidecarLocation) throws -> LeftoverTemp {
        let tempData = try folder.read(location.tempName)
        let sidecar = try folder.read(location.sidecarName)
        return LeftoverTemp(
            tempName: location.tempName,
            intended: tempData.flatMap { try? SidecarEditor.read($0) },
            onDisk: sidecar.map { try? SidecarEditor.read($0) } ?? .empty,
            sidecarMissing: sidecar == nil)
    }

    /// Removes the temp file this same write created, after a failed step.
    private static func removeOwnTemp(_ folder: any SidecarFolder, _ temp: String) {
        _ = try? folder.remove(temp)
    }
}
