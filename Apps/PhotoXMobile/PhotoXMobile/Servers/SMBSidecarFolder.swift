import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSMB
import PhotoXSidecar

/// A folder on a saved server open for sidecar writes (`AppFileSystem`,
/// through the write queue): every call is one request (or one compound) on
/// a pooled connection, on a name inside `path`, and only on
/// `SidecarName.isWritable` names (any plain name for `fingerprint`).
final class SMBSidecarFolder: SidecarFolder {
    let pool: SMBPool
    let path: String

    init(pool: SMBPool, path: String) {
        self.pool = pool
        self.path = path
    }

    /// `name` inside the folder (the share's top level when `path` is "").
    private func full(_ name: String) -> String { path.isEmpty ? name : path + "/" + name }

    /// A name inside `path` only: "\\" is SMB's own separator, ":" a stream.
    private static func plain(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\") && !name.contains(":")
    }

    private func check(_ operation: FileSystemError.Operation, _ name: String) throws(FileSystemError) {
        guard SidecarName.isWritable(name), Self.plain(name) else { throw FileSystemError(operation, name: name, code: EPERM) }
    }

    private func call<T>(_ operation: FileSystemError.Operation, _ name: String,
                         _ body: (SMBConnection) throws(SMBError) -> T) throws(SMBError) -> T {
        do {
            return try pool.use { connection in try body(connection) }
        } catch {
            throw SMBSupport.smb(error)
        }
    }

    /// The name isn't there (the folder is: a missing folder is a
    /// "path not found", which throws).
    private static func nameMissing(_ error: SMBError) -> Bool {
        !error.disconnected && (error.status == SMBStatus.objectNameNotFound || error.status == SMBStatus.noSuchFile)
    }

    /// A failure as the writer reads it: a missing folder is `.open`
    /// ENOENT (the folder is gone).
    private static func failure(_ operation: FileSystemError.Operation, _ name: String, _ error: SMBError) -> FileSystemError {
        if error.status == SMBStatus.objectPathNotFound { return FileSystemError(.open, name: name, code: ENOENT) }
        return FileSystemError(operation, name: name, code: error.code)
    }

    /// Sidecars are small: more than 16 MB is refused (EFBIG), as on a card.
    static let largest = 16 * 1024 * 1024

    func read(_ name: String) throws(FileSystemError) -> Data? {
        try check(.read, name)
        let data: Data
        do throws(SMBError) {
            data = try call(.read, name) { (c: SMBConnection) throws(SMBError) in try c.read(full(name), length: Self.largest + 1) }
        } catch {
            if Self.nameMissing(error) { return nil }
            throw Self.failure(.read, name, error)
        }
        guard data.count <= Self.largest else { throw FileSystemError(.read, name: name, code: EFBIG) }
        return data
    }

    func exists(_ name: String) throws(FileSystemError) -> Bool {
        try check(.attributes, name)
        do throws(SMBError) {
            return try call(.attributes, name) { (c: SMBConnection) throws(SMBError) in try c.exists(full(name)) }
        } catch {
            throw Self.failure(.attributes, name, error)
        }
    }

    /// Created only if absent, written, flushed (SMB FLUSH on the file:
    /// the server's own commit, not a device-level F_FULLFSYNC), closed.
    /// A failure to create is `.create` (EEXIST when the name is taken);
    /// any later step's is `.write`, so the writer removes its temp file.
    func createNew(_ name: String, contents: Data) throws(FileSystemError) -> SyncLevel {
        try check(.create, name)
        do throws(SMBError) {
            try call(.create, name) { (c: SMBConnection) throws(SMBError) in try c.create(full(name), data: contents) }
        } catch {
            // Only once the file was made is a failure a write's (the writer
            // then removes its temp file); before that (connecting, creating)
            // it's the create's.
            throw Self.failure(["write", "flush", "close"].contains(error.operation) ? .write : .create, name, error)
        }
        return .fsyncOnly
    }

    func rename(_ from: String, to: String, replacing: Bool) throws(FileSystemError) {
        try check(.rename, from)
        try check(.rename, to)
        do throws(SMBError) {
            try call(.rename, to) { (c: SMBConnection) throws(SMBError) in
                try c.rename(full(from), to: full(to), replacing: replacing)
            }
        } catch {
            // Windows, and Samba, refuse to replace a file another app has
            // open (Lightroom reading the sidecar) with "access denied":
            // passing, so retried (ETXTBSY), where EACCES would be final.
            if replacing, error.status == SMBStatus.accessDenied { throw FileSystemError(.rename, name: to, code: ETXTBSY) }
            throw Self.failure(.rename, to, error)
        }
    }

    func remove(_ name: String) throws(FileSystemError) {
        guard SidecarName.isTemp(name), Self.plain(name) else { throw FileSystemError(.remove, name: name, code: EPERM) }
        do throws(SMBError) {
            try call(.remove, name) { (c: SMBConnection) throws(SMBError) in try c.removeFile(full(name)) }
        } catch {
            throw Self.failure(.remove, name, error)
        }
    }

    /// SMB has no folder flush PhotoX can rely on: the server commits a
    /// rename itself before it answers. Nothing is sent; reported as the
    /// weaker level (`fsyncOnly`), never `full`.
    func sync() throws(FileSystemError) -> SyncLevel { .fsyncOnly }

    func fingerprint(of name: String) throws(FileSystemError) -> FileFingerprint? {
        guard Self.plain(name) else {
            throw FileSystemError(.attributes, name: name, code: EINVAL)
        }
        do throws(SMBError) {
            let entry = try call(.attributes, name) { (c: SMBConnection) throws(SMBError) in try c.stat(full(name)) }
            return FileFingerprint(name: name, size: entry.size,
                                   modificationTimeNanos: Int64((entry.modified.timeIntervalSince1970 * 1e9).rounded()))
        } catch {
            if Self.nameMissing(error) { return nil }
            throw Self.failure(.attributes, name, error)
        }
    }
}
