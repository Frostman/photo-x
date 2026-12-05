import Darwin
import Foundation

/// The only code in the probe that writes next to photos (CLAUDE.md
/// invariant 5): it creates or replaces exactly one kind of file,
/// `<stem>.xmp`, plus, for the temp-file methods, that write's own temp file
/// `.<stem>.xmp.photox-next` in the same folder. Callers pass only
/// `PhotoEntry.xmpURL`; anything not named `<stem>.xmp` is refused.
///
/// Every write names the drive it expects (`Drive`: filesystem id and
/// volume UUID, taken when the folder was opened and checked against the
/// saved volume). Each write opens the folder once, checks that handle is
/// still on that drive, and then does everything relative to the handle
/// (`openat`, `renameat`, `unlinkat`). A card pulled and another inserted
/// at the same path can't be reached through the old handle: the write
/// fails instead.
///
/// `replacing` says whether the caller read an existing XMP. When it
/// didn't, the new file must not land on one that appeared meanwhile: the
/// rename is exclusive (or, where the drive can't do that, refused if a
/// file is there).
///
/// The ways compared by the XMP test:
/// - `tempRename` (used by the viewer): create the temp file (only if it
///   doesn't exist: a leftover from an interrupted write is reported, never
///   overwritten or deleted), write, F_FULLFSYNC (asks the card to commit
///   its own write cache; falls back to fsync), rename over the XMP, then
///   the same flush for the folder so the rename itself is on the card.
///   Every step's result is recorded.
/// - `tempRenameFileFlush`: the same without the folder flush. A pull right
///   after the write can bring back the previous XMP (the last decision
///   lost), never a broken one. The folder flush could then be batched.
/// - `tempRenameNoFlush`: no flushes at all, to see what they cost. A pull
///   can leave an empty or partial XMP.
/// - `foundationAtomic`: `Data.write(.atomic)`, what the Mac app does today.
///   Foundation picks the temp file's name and folder itself (by path).
/// - `inPlace`: truncate and write the XMP directly. Not crash-safe; only a
///   baseline for timing.
enum XMPFileWrite {
    enum Method: String, Codable, Sendable, CaseIterable {
        case tempRename, tempRenameFileFlush, tempRenameNoFlush, foundationAtomic, inPlace
    }

    /// The mounted volume a folder is on: the filesystem id (from the open
    /// folder) and the volume UUID (read fresh, never from a URL cache), or
    /// for a network share without a UUID its mount source
    /// (`mnt:` + source, same rule as `VolumeIdentity.isShareSource`).
    /// Either part can repeat on its own; together they tell volumes apart.
    struct Drive: Sendable, Equatable {
        let fsid: [Int32]
        let volume: String

        /// Comparable with `VolumeIdentity.identity` (hashed the same way).
        var identity: String {
            volume.hasPrefix("mnt:") ? "mnt:" + privacyHash(String(volume.dropFirst(4))) : privacyHash(volume)
        }

        static func of(_ folder: URL) -> Drive? {
            let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            return of(fd: fd, folder: folder)
        }

        fileprivate static func of(fd: Int32, folder: URL) -> Drive? {
            var s = statfs()
            guard fstatfs(fd, &s) == 0 else { return nil }
            let fsid = [s.f_fsid.val.0, s.f_fsid.val.1]
            // A new URL object: resource values are cached per URL instance.
            let fresh = URL(fileURLWithPath: folder.path, isDirectory: true)
            if let uuid = try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString {
                return Drive(fsid: fsid, volume: uuid)
            }
            // No UUID: only a network share, by its mount source (from this handle's mount),
            // with the same "not local" checks the saved folder went through.
            guard s.f_flags & UInt32(MNT_LOCAL) == 0,
                  (try? fresh.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false else { return nil }
            let source = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            return VolumeIdentity.isShareSource(source) ? Drive(fsid: fsid, volume: "mnt:" + source) : nil
        }
    }

    struct Result: Codable, Sendable {
        var ok = false
        var ms: Double = 0
        /// What happened at each step, errno included ("fullfsync ok", "rename errno 22").
        var steps: [String] = []
        var error: String?
        /// The temp file already existed: an earlier write was interrupted.
        var leftover = false
        /// F_FULLFSYNC failed and plain fsync was used instead (file or folder).
        var fullSyncFallback = false
        /// The folder flush after the rename failed (the rename may not be on the card yet).
        var folderSyncFailed = false
        var renameErrno: Int32?
    }

    static let tempSuffix = ".photox-next"

    static func tempName(for xmp: URL) -> String { "." + xmp.lastPathComponent + tempSuffix }

    static func tempURL(for xmp: URL) -> URL {
        xmp.deletingLastPathComponent().appending(path: tempName(for: xmp), directoryHint: .notDirectory)
    }

    /// No file name in it (it goes into reports); the UI names the photo.
    static let leftoverMessage = "a temp file from an interrupted write is still there (hidden, ends in .photox-next); remove it on a Mac (ls -la in Terminal), then rate again"

    static func write(_ data: Data, to xmp: URL, method: Method, drive: Drive, replacing: Bool) -> Result {
        guard xmp.pathExtension.lowercased() == "xmp", !xmp.lastPathComponent.hasPrefix(".") else {
            return Result(error: "refused: not a <stem>.xmp file")
        }
        let clock = ContinuousClock()
        let start = clock.now
        let folder = xmp.deletingLastPathComponent()
        var r: Result
        let dir = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY)
        if dir < 0 {
            r = Result(error: "open folder: errno \(errno)")
        } else {
            defer { close(dir) }
            if Drive.of(fd: dir, folder: folder) != drive {
                r = Result(error: "refused: the folder is no longer on the same drive")
            } else {
                let name = xmp.lastPathComponent
                switch method {
                case .tempRename: r = tempRename(data, dir: dir, name: name, replacing: replacing, flushFile: true, flushFolder: true)
                case .tempRenameFileFlush: r = tempRename(data, dir: dir, name: name, replacing: replacing, flushFile: true, flushFolder: false)
                case .tempRenameNoFlush: r = tempRename(data, dir: dir, name: name, replacing: replacing, flushFile: false, flushFolder: false)
                case .foundationAtomic: r = foundationAtomic(data, to: xmp, dir: dir, replacing: replacing)
                case .inPlace: r = inPlace(data, dir: dir, name: name, replacing: replacing)
                }
            }
        }
        r.ms = ((clock.now - start) / .milliseconds(1) * 100).rounded() / 100
        return r
    }

    private static func tempRename(_ data: Data, dir: Int32, name: String, replacing: Bool,
                                   flushFile: Bool, flushFolder: Bool) -> Result {
        var r = Result()
        let temp = "." + name + tempSuffix
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            let e = errno
            r.leftover = e == EEXIST
            r.error = e == EEXIST ? leftoverMessage : "create temp: errno \(e)"
            return r
        }
        r.steps.append("create ok")
        if let failed = writeAll(fd, data) {
            close(fd)
            discardOwnTemp(dir, temp)
            r.error = "write temp: errno \(failed)"
            return r
        }
        if flushFile, let failed = flush(fd, into: &r) {
            close(fd)
            discardOwnTemp(dir, temp)
            r.error = "flush temp: \(failed)"
            return r
        }
        guard close(fd) == 0 else {
            let e = errno
            discardOwnTemp(dir, temp)
            r.error = "close temp: errno \(e)"
            return r
        }
        if replacing {
            let e = renameTemp(dir, temp, to: name)
            guard e == 0 else {
                r.renameErrno = e
                discardOwnTemp(dir, temp)
                r.error = "rename over the XMP: errno \(e)"
                return r
            }
            r.steps.append("rename ok")
        } else if renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 {
            r.steps.append("rename (new file) ok")
        } else {
            let e = errno
            if e == EEXIST {
                discardOwnTemp(dir, temp)
                r.error = "an XMP appeared while writing; not replaced"
                return r
            }
            // The drive can't rename exclusively: check, then rename.
            r.steps.append("exclusive rename errno \(e)")
            switch presence(dir, name) {
            case .absent: break
            case .present:
                discardOwnTemp(dir, temp)
                r.error = "an XMP appeared while writing; not replaced"
                return r
            case .unknown(let e2):
                discardOwnTemp(dir, temp)
                r.error = "couldn't check for an existing XMP: errno \(e2)"
                return r
            }
            let e2 = renameTemp(dir, temp, to: name)
            guard e2 == 0 else {
                r.renameErrno = e2
                discardOwnTemp(dir, temp)
                r.error = "rename to the XMP: errno \(e2)"
                return r
            }
            r.steps.append("rename ok")
        }
        if flushFolder {
            let (ok, fallback, step) = syncFolder(dir)
            r.steps.append(step)
            r.folderSyncFailed = !ok
            if fallback { r.fullSyncFallback = true }
        }
        r.ok = true
        return r
    }

    /// Foundation works by path; the folder handle is only used to check
    /// that nothing is at the name before creating a new file.
    private static func foundationAtomic(_ data: Data, to xmp: URL, dir: Int32, replacing: Bool) -> Result {
        var r = Result()
        if !replacing {
            switch presence(dir, xmp.lastPathComponent) {
            case .absent: break
            case .present: r.error = "an XMP appeared while writing; not replaced"; return r
            case .unknown(let e): r.error = "couldn't check for an existing XMP: errno \(e)"; return r
            }
        }
        do {
            try data.write(to: xmp, options: .atomic)
            r.steps.append("Foundation atomic write ok")
            r.ok = true
        } catch {
            r.error = "Foundation atomic write: \(FolderStore.describe(error))"
        }
        return r
    }

    private static func inPlace(_ data: Data, dir: Int32, name: String, replacing: Bool) -> Result {
        var r = Result()
        let flags = replacing ? O_WRONLY | O_TRUNC | O_NOFOLLOW : O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW
        let fd = openat(dir, name, flags, 0o644)
        guard fd >= 0 else {
            r.error = "open: errno \(errno)"
            return r
        }
        r.steps.append("open ok")
        defer { close(fd) }
        if let failed = writeAll(fd, data) {
            r.error = "write: errno \(failed)"
            return r
        }
        if let failed = flush(fd, into: &r) {
            r.error = "flush: \(failed)"
            return r
        }
        r.ok = true
        return r
    }

    /// errno, or nil when every byte was written.
    private static func writeAll(_ fd: Int32, _ data: Data) -> Int32? {
        data.withUnsafeBytes { raw -> Int32? in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                if n == 0 { return EIO }
                offset += n
            }
            return nil
        }
    }

    /// `fcntl`/`fsync` retried on EINTR.
    private static func retrying(_ call: () -> Int32) -> Int32 {
        while true {
            if call() == 0 { return 0 }
            if errno != EINTR { return errno }
        }
    }

    /// F_FULLFSYNC, else fsync. A description of both errors when both fail.
    private static func flush(_ fd: Int32, into r: inout Result) -> String? {
        let full = retrying { fcntl(fd, F_FULLFSYNC) }
        if full == 0 {
            r.steps.append("fullfsync ok")
            return nil
        }
        r.fullSyncFallback = true
        let plain = retrying { fsync(fd) }
        guard plain == 0 else { return "fullfsync errno \(full), fsync errno \(plain)" }
        r.steps.append("fullfsync errno \(full), fsync ok")
        return nil
    }

    /// Flushes the folder entry (the rename) the same way.
    private static func syncFolder(_ dir: Int32) -> (ok: Bool, fallback: Bool, step: String) {
        let full = retrying { fcntl(dir, F_FULLFSYNC) }
        if full == 0 { return (true, false, "folder fullfsync ok") }
        let plain = retrying { fsync(dir) }
        return plain == 0 ? (true, true, "folder fullfsync errno \(full), fsync ok")
                          : (false, true, "folder sync errno \(full)/\(plain)")
    }

    private static func renameTemp(_ dir: Int32, _ temp: String, to name: String) -> Int32 {
        renameat(dir, temp, dir, name) == 0 ? 0 : errno
    }

    /// Removes the temp file this same call just created, after a failed
    /// step, through the same folder handle (never a different card).
    /// Never used on a temp file found already there.
    private static func discardOwnTemp(_ dir: Int32, _ temp: String) {
        _ = unlinkat(dir, temp, 0)
    }

    private enum Presence { case absent, present, unknown(Int32) }

    private static func presence(_ dir: Int32, _ name: String) -> Presence {
        var s = stat()
        if fstatat(dir, name, &s, AT_SYMLINK_NOFOLLOW) == 0 { return .present }
        return errno == ENOENT ? .absent : .unknown(errno)
    }

    struct DriveChanged: Error, CustomStringConvertible {
        var description: String { "the folder is gone or no longer on the same drive" }
    }

    /// The XMP's bytes past iOS's file cache, read through a folder handle
    /// checked against `drive` (like every write). nil only when the folder
    /// is there on that drive and has no such file; a missing folder, a
    /// different card or any other error throws, so a sidecar that can't be
    /// read right now is never mistaken for a missing one.
    static func read(_ url: URL, drive: Drive) throws -> Data? {
        let folder = url.deletingLastPathComponent()
        let dir = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY)
        guard dir >= 0 else { throw DriveChanged() }
        defer { close(dir) }
        guard Drive.of(fd: dir, folder: folder) == drive else { throw DriveChanged() }
        let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            let e = errno
            if e == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if n == 0 { return out }
            out.append(buf, count: n)
        }
    }

    /// `read` for a file that must exist (a read-back after a write).
    static func readBack(_ url: URL, drive: Drive) throws -> Data {
        guard let data = try read(url, drive: drive) else { throw POSIXError(.ENOENT) }
        return data
    }
}
