import Foundation
import PhotoXModel

/// The real file system, through POSIX calls. Callers hold the folder's
/// security-scoped access while they use it.
public struct LocalFileSystem: FileSystem {
    /// Reads skip the file cache (`F_NOCACHE`, best effort) so a measurement
    /// sees what a fresh card costs. Off by default: the app benefits from
    /// the cache (a header read followed by a decode of the same file).
    public var uncachedReads: Bool

    public init(uncachedReads: Bool = false) {
        self.uncachedReads = uncachedReads
    }

    public func names(in folder: URL) throws(FileSystemError) -> [String] {
        var names: [String] = []
        try list(folder) { name, _, _ in names.append(name) }
        return names
    }

    public func listing(in folder: URL) throws(FileSystemError) -> FolderListing {
        var out = FolderListing()
        out.device = try list(folder) { name, type, dir in
            out.names.append(name)
            switch Int32(type) {
            case DT_DIR: out.folders.insert(name)
            case DT_UNKNOWN:
                // A volume that doesn't say it in the listing: a look at
                // each that isn't a photo's file by its name.
                guard PhotoFile.Role(fileName: name) == nil else { return }
                var info = stat()
                if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR { out.folders.insert(name) }
            default: break
            }
        }
        return out
    }

    /// Reads the directory `folder`: each name with its kind (`d_type`) and
    /// the open folder. Returns the volume it's on.
    @discardableResult
    private func list(_ folder: URL, _ each: (String, UInt8, Int32) -> Void) throws(FileSystemError) -> Int32? {
        // Names only, measured fastest on device for cards and shares; no
        // per-file attribute lookups.
        guard let dir = opendir(folder.path) else {
            throw FileSystemError(.list, name: folder.lastPathComponent, code: errno)
        }
        defer { closedir(dir) }
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw FileSystemError(.list, name: folder.lastPathComponent, code: errno) }
                var info = stat()
                return fstat(dirfd(dir), &info) == 0 ? info.st_dev : nil
            }
            // Read the name in place: the record is only `d_reclen` bytes
            // long, so copying the whole 1024-byte `d_name` could read past it.
            let length = Int(entry.pointee.d_namlen)
            let base = UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \.d_name)!
            let name = String(decoding: UnsafeRawBufferPointer(start: base, count: length), as: UTF8.self)
            if name != ".", name != ".." { each(name, entry.pointee.d_type, dirfd(dir)) }
        }
    }

    public func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try entry(file).fingerprint }

    public func entry(_ file: URL) throws(FileSystemError) -> FolderEntry {
        var info = stat()
        guard stat(file.path, &info) == 0 else {
            throw FileSystemError(.attributes, name: file.lastPathComponent, code: errno)
        }
        let nanos = FileFingerprint.nanos(seconds: Int64(info.st_mtimespec.tv_sec), nanoseconds: Int64(info.st_mtimespec.tv_nsec))
        return FolderEntry(FileFingerprint(name: file.lastPathComponent, size: Int64(info.st_size), modificationTimeNanos: nanos),
                           isFolder: info.st_mode & S_IFMT == S_IFDIR)
    }

    public func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        precondition(offset >= 0 && length >= 0, "negative offset or length")
        let name = file.lastPathComponent
        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw FileSystemError(.open, name: name, code: errno) }
        defer { close(fd) }
        // Best effort: some volumes refuse it, and reads are still correct.
        if uncachedReads { _ = fcntl(fd, F_NOCACHE, 1) }

        // Never allocate more than the file holds past `offset`.
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw FileSystemError(.read, name: name, code: errno) }
        let available = max(0, Int64(info.st_size) - offset)
        let length = Int(min(Int64(length), available))

        var data = Data(count: length)
        var done = 0
        var failure: Int32?
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while done < length {
                let n = pread(fd, base + done, length - done, off_t(offset) + off_t(done))
                if n > 0 { done += n; continue }
                if n == 0 { break }          // end of file
                if errno == EINTR { continue }
                failure = errno
                break
            }
        }
        if let failure { throw FileSystemError(.read, name: name, code: failure) }
        if done < length { data.removeSubrange(done...) }
        return data
    }
}
