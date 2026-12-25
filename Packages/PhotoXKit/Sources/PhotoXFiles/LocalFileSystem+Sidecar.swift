import Darwin
import Foundation
import PhotoXModel

extension LocalFileSystem: SidecarFileSystem {
    public func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? {
        let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError(.volume, name: folder.lastPathComponent, code: errno) }
        defer { Darwin.close(fd) }
        return try Self.identity(fd: fd, folder: folder)
    }

    public func withFolder<T>(_ folder: URL, on volume: VolumeIdentity,
                              _ body: (any SidecarFolder) throws -> T) throws -> T {
        let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError(.open, name: folder.lastPathComponent, code: errno) }
        let open = LocalSidecarFolder(fd: fd)
        defer { open.close() }
        guard try Self.identity(fd: fd, folder: folder) == volume else { throw FileSystemError.wrongVolume(folder) }
        return try body(open)
    }

    /// The volume UUID, read fresh (resource values are cached per URL
    /// object), or for a network share without one, its mount source.
    static func identity(fd: Int32, folder: URL) throws(FileSystemError) -> VolumeIdentity? {
        var s = statfs()
        guard fstatfs(fd, &s) == 0 else { throw FileSystemError(.volume, name: folder.lastPathComponent, code: errno) }
        let fresh = URL(fileURLWithPath: folder.path, isDirectory: true)
        if let uuid = try? fresh.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, !uuid.isEmpty {
            return VolumeIdentity(kind: .volumeUUID, value: uuid)
        }
        guard s.f_flags & UInt32(MNT_LOCAL) == 0 else { return nil }
        let source = withUnsafeBytes(of: &s.f_mntfromname) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard VolumeIdentity.isShareSource(source) else { return nil }
        // The source alone can repeat across shares of one server; with the
        // volume name it tells them apart (as measured on device).
        let name = (try? fresh.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? ""
        return VolumeIdentity(kind: .shareSource, value: source + "|" + name)
    }
}

/// A folder open for sidecar writes; every call is relative to its handle.
final class LocalSidecarFolder: SidecarFolder {
    private var fd: Int32

    init(fd: Int32) { self.fd = fd }

    func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    deinit { close() }

    private func check(_ op: FileSystemError.Operation, _ name: String) throws(FileSystemError) {
        guard SidecarName.isWritable(name) else { throw FileSystemError.notASidecar(op, name) }
    }

    func read(_ name: String) throws(FileSystemError) -> Data? {
        try check(.read, name)
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else {
            let e = errno
            if e == ENOENT { return nil }
            throw FileSystemError(.open, name: name, code: e)
        }
        defer { Darwin.close(file) }
        _ = fcntl(file, F_NOCACHE, 1)
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(file, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw FileSystemError(.read, name: name, code: errno)
            }
            if n == 0 { return out }
            out.append(buffer, count: n)
            if out.count > 16 * 1024 * 1024 { throw FileSystemError(.read, name: name, code: EFBIG) }
        }
    }

    func exists(_ name: String) throws(FileSystemError) -> Bool {
        try check(.attributes, name)
        var s = stat()
        if fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        let e = errno
        if e == ENOENT { return false }
        throw FileSystemError(.attributes, name: name, code: e)
    }

    func createNew(_ name: String, contents: Data) throws(FileSystemError) -> SyncLevel {
        try check(.create, name)
        let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw FileSystemError(.create, name: name, code: errno) }
        var closed = false
        defer { if !closed { Darwin.close(file) } }
        let failed: Int32? = contents.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(file, raw.baseAddress! + offset, raw.count - offset)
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
        let level = try Self.flush(file, name: name)
        closed = true
        guard Darwin.close(file) == 0 else { throw FileSystemError(.write, name: name, code: errno) }
        return level
    }

    func rename(_ from: String, to: String, replacing: Bool) throws(FileSystemError) {
        try check(.rename, from)
        try check(.rename, to)
        let result = replacing
            ? renameat(fd, from, fd, to)
            : renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL))
        guard result == 0 else { throw FileSystemError(.rename, name: to, code: errno) }
    }

    /// Only PhotoX's own temp files are ever removed, never a sidecar.
    func remove(_ name: String) throws(FileSystemError) {
        guard SidecarName.isTemp(name) else { throw FileSystemError.notASidecar(.remove, name) }
        guard unlinkat(fd, name, 0) == 0 else { throw FileSystemError(.remove, name: name, code: errno) }
    }

    func sync() throws(FileSystemError) -> SyncLevel {
        try Self.flush(fd, name: ".")
    }

    /// One `fstatat` on the folder's handle: reads attributes only. Follows
    /// a link as indexing's `stat` does, so the two agree.
    func fingerprint(of name: String) throws(FileSystemError) -> FileFingerprint? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw FileSystemError(.attributes, name: name, code: EINVAL)
        }
        var s = stat()
        guard fstatat(fd, name, &s, 0) == 0 else {
            let e = errno
            if e == ENOENT { return nil }
            throw FileSystemError(.attributes, name: name, code: e)
        }
        let nanos = FileFingerprint.nanos(seconds: Int64(s.st_mtimespec.tv_sec), nanoseconds: Int64(s.st_mtimespec.tv_nsec))
        return FileFingerprint(name: name, size: Int64(s.st_size), modificationTimeNanos: nanos)
    }

    private static func retrying(_ call: () -> Int32) -> Int32 {
        while true {
            if call() == 0 { return 0 }
            if errno != EINTR { return errno }
        }
    }

    /// `F_FULLFSYNC`; plain `fsync` only where the volume doesn't support it.
    private static func flush(_ fd: Int32, name: String) throws(FileSystemError) -> SyncLevel {
        let full = retrying { fcntl(fd, F_FULLFSYNC) }
        if full == 0 { return .full }
        guard full == ENOTSUP || full == EINVAL || full == ENOTTY else {
            throw FileSystemError(.sync, name: name, code: full)
        }
        let e = retrying { fsync(fd) }
        guard e == 0 else { throw FileSystemError(.sync, name: name, code: e) }
        return .fsyncOnly
    }
}
