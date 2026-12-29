import Darwin
import Foundation

/// The names export may write in its target folder (CLAUDE.md invariant 5,
/// the Export exception): a photo's own file name (`DSC00001.HIF`,
/// `DSC00001.xmp`) and, while that file is being written, its temp file
/// `.<name>.<run>.photox-part`, where `<run>` is 8 letters and digits of
/// this export's own. Only this run's temp files are ever removed (its own
/// file, after a failure or a stop), and the old `.xmp` of a photo the user
/// replaces, once they confirmed it; nothing else is removed or renamed.
public enum ExportName {
    public static let tempSuffix = ".photox-part"
    static let runLength = 8

    /// `.<name>.<run>.photox-part`, in the same folder.
    public static func temp(for name: String, run: String) -> String { "." + name + "." + run + tempSuffix }

    /// A fresh run tag: 8 lowercase letters and digits.
    public static func newRun() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0 ..< runLength).map { _ in chars.randomElement()! })
    }

    /// A plain file name: not hidden, no path separator, no control
    /// characters, not `.` or `..`, and not too long for a temp file.
    public static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            && temp(for: name, run: String(repeating: "x", count: runLength)).utf8.count <= 255
    }

    /// A sidecar's name (`DSC00001.xmp`, any case): the only kind of file
    /// besides its own temp files export may remove.
    public static func isSidecar(_ name: String) -> Bool { isPlain(name) && name.lowercased().hasSuffix(".xmp") }

    /// One of export's temp files, of any run (an unfinished copy).
    public static func isTemp(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(tempSuffix) else { return false }
        let middle = name.dropFirst().dropLast(tempSuffix.count)
        guard let dot = middle.lastIndex(of: ".") else { return false }
        let run = middle[middle.index(after: dot)...]
        return run.count == runLength && run.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
            && isPlain(String(middle[..<dot]))
    }
}

/// A target folder opened for export, after it was checked not to be the
/// folder the photos are in. Every call is relative to the open folder,
/// and only on `ExportName` names. Used by one export at a time.
public protocol ExportFolder: AnyObject {
    /// Free space on the target's volume, in bytes.
    func availableBytes() throws -> Int64
    /// The largest file its format takes; nil when that's not known, or no
    /// file comes near it.
    var largestFile: Int64? { get }
    /// Starts writing `name`, `size` bytes, into this run's temp file for
    /// it. The file itself isn't touched until `commit`.
    func begin(_ name: String, size: Int64) throws -> any ExportFileWriter
    /// Renames `name`'s finished temp file to `name`. With `replacing: false`
    /// an existing `name` is never touched: `.taken`, and the temp file is
    /// left (the caller removes it). With `replacing: true` the rename goes
    /// over it, in one step: `.replaced` if something was there. A name
    /// taken by a folder is never replaced: `.taken`.
    func commit(_ name: String, replacing: Bool) throws -> ExportCommit
    /// Removes this run's temp file for `name`, if there is one.
    func removeTemp(for name: String) throws
    /// Removes the sidecar `name` of a photo the user is replacing (only a
    /// file, and only `ExportName.isSidecar` names); already gone is fine.
    func removeSidecar(_ name: String) throws
    /// Flushes the folder itself, so the renames are on the device.
    func sync() throws
}

extension ExportFolder {
    public var largestFile: Int64? { nil }
}

/// What `ExportFolder.commit` did.
public enum ExportCommit: Sendable, Equatable {
    /// A new file under the name.
    case created
    /// Renamed over what was there.
    case replaced
    /// The name was taken: nothing renamed.
    case taken
}

/// Writes one file's temp file.
public protocol ExportFileWriter: AnyObject {
    func write(_ data: Data) throws
    /// Flushes the file to the device, gives it the original's modification
    /// time (so the next export sees it as the same file; best effort: a
    /// volume that refuses it only makes the next export ask again) and
    /// closes it.
    func finish(modificationTimeNanos: Int64) throws
    /// Closes it without finishing (the caller removes the temp file).
    func close()
}

/// The write side for export. Only the exporter uses it.
public protocol ExportFileSystem: FileSystem {
    /// Whether `target` is the folder `source` (the folder the photos are
    /// in), by the open folders' device and file number, or by path when
    /// the volume reports none. A folder that can't be opened is not.
    func isSameFolder(_ target: URL, as source: URL) -> Bool

    /// Whether `target` is `source` or a folder anywhere inside it, however
    /// each was reached: Export never writes there.
    func isFolder(_ target: URL, in source: URL) -> Bool

    /// Opens `target`, refuses it if it's `source` or inside it
    /// (`FileSystemError` with operation `.target` and `EPERM`), runs
    /// `body`, and closes it.
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T
}

extension FileSystemError {
    /// The export target is the folder the photos are in, or inside it.
    public static func sameFolder(_ target: URL) -> FileSystemError {
        FileSystemError(.target, name: target.lastPathComponent, code: EPERM)
    }

    public var isSameFolder: Bool { operation == .target && code == EPERM }

    /// An export call on a name it may not touch.
    static func notExportable(_ operation: Operation, _ name: String) -> FileSystemError {
        FileSystemError(operation, name: name, code: EPERM)
    }
}

extension LocalFileSystem: ExportFileSystem {
    public func isSameFolder(_ target: URL, as source: URL) -> Bool {
        let t = Darwin.open(target.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard t >= 0 else { return false }
        defer { Darwin.close(t) }
        let s = Darwin.open(source.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard s >= 0 else { return Self.samePath(target, source) }
        defer { Darwin.close(s) }
        return Self.same(t, s, target, source)
    }

    public func isFolder(_ target: URL, in source: URL) -> Bool {
        let t = Darwin.open(target.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard t >= 0 else { return Self.isPath(Self.path(target), in: Self.path(source)) }
        defer { Darwin.close(t) }
        return Self.isOpen(t, target, in: source)
    }

    /// `isFolder(_:in:)` for the open folder `t`. Two ways, either is
    /// enough: up from it folder by folder (iOS lets the app open the ones
    /// under a folder it was given, whatever path it took), and the paths.
    private static func isOpen(_ t: Int32, _ target: URL, in source: URL) -> Bool {
        if isPath(path(target), in: path(source)) { return true }
        let s = Darwin.open(source.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard s >= 0 else { return false }
        defer { Darwin.close(s) }
        if let there = realPath(t), let here = realPath(s), isPath(there, in: here) { return true }
        var fd = dup(t)
        defer { if fd >= 0 { Darwin.close(fd) } }
        for _ in 0 ..< 256 where fd >= 0 {
            if sameFile(fd, s) { return true }
            let up = openat(fd, "..", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            // The top is its own parent.
            let top = up >= 0 && sameFile(up, fd)
            Darwin.close(fd)
            fd = up
            if top { break }
        }
        return false
    }

    private static func isPath(_ path: String, in folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    public func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        let fd = Darwin.open(target.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError(.open, name: target.lastPathComponent, code: errno) }
        let folder = LocalExportFolder(fd: fd, run: ExportName.newRun())
        defer { folder.close() }
        if Self.isOpen(fd, target, in: source) { throw FileSystemError.sameFolder(target) }
        return try body(folder)
    }

    /// One folder: the same device and file number (when the volume has
    /// real file numbers), or the same path.
    private static func same(_ a: Int32, _ b: Int32, _ aURL: URL, _ bURL: URL) -> Bool {
        if sameFile(a, b) { return true }
        // Different numbers can still be one folder where a share reports
        // none or made-up ones: the paths decide then.
        if samePath(aURL, bURL) { return true }
        guard let pa = realPath(a), let pb = realPath(b) else { return false }
        return pa == pb
    }

    private static func sameFile(_ a: Int32, _ b: Int32) -> Bool {
        var sa = stat(), sb = stat()
        return fstat(a, &sa) == 0 && fstat(b, &sb) == 0 && sa.st_ino != 0 && sb.st_ino != 0
            && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    private static func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    private static func samePath(_ a: URL, _ b: URL) -> Bool { path(a) == path(b) }

    private static func realPath(_ fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// A target folder open for export; every call is relative to its handle.
final class LocalExportFolder: ExportFolder {
    private var fd: Int32
    private let run: String

    init(fd: Int32, run: String) {
        self.fd = fd
        self.run = run
    }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    deinit { close() }

    private func check(_ op: FileSystemError.Operation, _ name: String) throws(FileSystemError) {
        guard ExportName.isPlain(name) else { throw FileSystemError.notExportable(op, name) }
    }

    func availableBytes() throws -> Int64 {
        var s = statfs()
        guard fstatfs(fd, &s) == 0 else { throw FileSystemError(.volume, name: ".", code: errno) }
        return Self.bytes(blocks: s.f_bavail, of: s.f_bsize)
    }

    /// FAT32 (`msdos`): a byte under 4 GiB.
    var largestFile: Int64? {
        var s = statfs()
        guard fstatfs(fd, &s) == 0 else { return nil }
        let format = withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return format == "msdos" ? (4 << 30) - 1 : nil
    }

    /// `blocks` × `size`, capped (some network volumes report made-up counts).
    static func bytes(blocks: UInt64, of size: UInt32) -> Int64 {
        let (bytes, overflow) = Int64(clamping: blocks).multipliedReportingOverflow(by: Int64(size))
        return overflow ? .max : bytes
    }

    func begin(_ name: String, size: Int64) throws -> any ExportFileWriter {
        try check(.create, name)
        let file = openat(fd, ExportName.temp(for: name, run: run), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw FileSystemError(.create, name: name, code: errno) }
        return LocalExportFileWriter(fd: file, name: name)
    }

    func commit(_ name: String, replacing: Bool) throws -> ExportCommit {
        try check(.rename, name)
        let temp = ExportName.temp(for: name, run: run)
        var s = stat()
        let there = fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0
        if there, s.st_mode & S_IFMT == S_IFDIR { return .taken }
        if replacing {
            guard renameat(fd, temp, fd, name) == 0 else {
                let e = errno
                if e == EISDIR || e == ENOTEMPTY { return .taken }
                throw FileSystemError(.rename, name: name, code: e)
            }
            return there ? .replaced : .created
        }
        if renameatx_np(fd, temp, fd, name, UInt32(RENAME_EXCL)) == 0 { return .created }
        let e = errno
        if e == EEXIST { return .taken }
        guard e == ENOTSUP || e == EINVAL else { throw FileSystemError(.rename, name: name, code: e) }
        // The volume can't rename exclusively (some shares): look, then rename.
        if fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 { return .taken }
        guard errno == ENOENT else { throw FileSystemError(.attributes, name: name, code: errno) }
        guard renameat(fd, temp, fd, name) == 0 else { throw FileSystemError(.rename, name: name, code: errno) }
        return .created
    }

    func removeTemp(for name: String) throws {
        try check(.remove, name)
        if unlinkat(fd, ExportName.temp(for: name, run: run), 0) != 0, errno != ENOENT {
            throw FileSystemError(.remove, name: name, code: errno)
        }
    }

    func removeSidecar(_ name: String) throws {
        guard ExportName.isSidecar(name) else { throw FileSystemError.notExportable(.remove, name) }
        // Never a folder: `unlinkat` without `AT_REMOVEDIR` refuses one.
        if unlinkat(fd, name, 0) != 0, errno != ENOENT { throw FileSystemError(.remove, name: name, code: errno) }
    }

    func sync() throws {
        try Self.flush(fd, name: ".")
    }

    /// `F_FULLFSYNC`, so the data is on the device and not just in its
    /// cache; plain `fsync` only where the volume doesn't support it.
    static func flush(_ fd: Int32, name: String) throws(FileSystemError) {
        func retrying(_ call: () -> Int32) -> Int32 {
            while true {
                if call() == 0 { return 0 }
                if errno != EINTR { return errno }
            }
        }
        let full = retrying { fcntl(fd, F_FULLFSYNC) }
        if full == 0 { return }
        guard full == ENOTSUP || full == EINVAL || full == ENOTTY else { throw FileSystemError(.sync, name: name, code: full) }
        let e = retrying { fsync(fd) }
        guard e == 0 else { throw FileSystemError(.sync, name: name, code: e) }
    }
}

final class LocalExportFileWriter: ExportFileWriter {
    private var fd: Int32
    private let name: String

    init(fd: Int32, name: String) {
        self.fd = fd
        self.name = name
    }

    deinit { close() }

    func write(_ data: Data) throws {
        let failed: Int32? = data.withUnsafeBytes { raw in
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
        if let failed { throw FileSystemError(.write, name: name, code: failed) }
    }

    func finish(modificationTimeNanos: Int64) throws {
        // The time first, so the flush covers it too.
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(modificationTimeNanos / 1_000_000_000),
                              tv_nsec: Int(modificationTimeNanos % 1_000_000_000))]
        if modificationTimeNanos < 0 { times[1] = timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)) }
        _ = futimens(fd, &times)
        try LocalExportFolder.flush(fd, name: name)
        let file = fd
        fd = -1
        guard Darwin.close(file) == 0 else { throw FileSystemError(.write, name: name, code: errno) }
    }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }
}
