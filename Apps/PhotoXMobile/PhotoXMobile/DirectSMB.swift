import Foundation
import PhotoXFiles
import PhotoXLabs
import PhotoXModel
import PhotoXSMB

/// PhotoXKit's read side over a direct SMB connection (`SMBPool`), so the
/// app's own indexer, image loader and Labs benchmark run on it unchanged.
/// URLs are `photox-smb://direct/<path inside the share>`: never a server
/// name, user or password.
final class SMBFileSystem: FileSystem, @unchecked Sendable {
    static let scheme = "photox-smb"
    let pool: SMBPool
    /// How whole files (anything over one piece) are read.
    let plan: SMBReadPlan
    /// Photos' sizes from listings and lookups (paths in the share), so a
    /// whole-photo read doesn't look the size up again. Photos only:
    /// originals don't change; a sidecar may.
    private let sizes = Sizes()
    /// Told every SMB error (a saved server's connections note what they
    /// say about the server). Set once, before use.
    var onError: (@Sendable (SMBError) -> Void)?

    init(pool: SMBPool, plan: SMBReadPlan = .oneAtATime) {
        self.pool = pool
        self.plan = plan
    }

    private final class Sizes: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: [String: Int64] = [:]
        subscript(path: String) -> Int64? {
            get { lock.withLock { bytes[path] } }
            set { lock.withLock { bytes[path] = newValue } }
        }
    }

    /// The URL of a path inside the share ("" for its root).
    static func url(_ path: String) -> URL {
        var url = URL(string: "\(scheme)://direct/")!
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        return url
    }

    /// The path inside the share of a URL made by `url(_:)`.
    static func path(_ url: URL) -> String {
        url.path(percentEncoded: false).split(separator: "/").joined(separator: "/")
    }

    func names(in folder: URL) throws(FileSystemError) -> [String] {
        let path = Self.path(folder)
        let entries = try call(.list, folder) { (c: SMBConnection) throws(SMBError) in try c.list(path) }
        for entry in entries where !entry.isDirectory && DirectSMBModel.isPhoto(entry.name) {
            sizes[path.isEmpty ? entry.name : path + "/" + entry.name] = entry.size
        }
        return entries.map(\.name)
    }

    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        try call(.attributes, file) { (c: SMBConnection) throws(SMBError) in
            let entry = try c.stat(Self.path(file))
            if DirectSMBModel.isPhoto(file.lastPathComponent) { sizes[Self.path(file)] = entry.size }
            return FileFingerprint(name: file.lastPathComponent, size: entry.size,
                                   modificationTimeNanos: Int64(entry.modified.timeIntervalSince1970 * 1e9))
        }
    }

    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let path = Self.path(file)
        // Not a photo (a sidecar, small, and it changes): one plain read.
        guard DirectSMBModel.isPhoto(file.lastPathComponent) else {
            do throws(SMBError) { return try pool.read(path, offset: offset, length: length, plan: .oneAtATime) } catch {
                onError?(error)
                throw FileSystemError(.read, name: file.lastPathComponent, code: error.code)
            }
        }
        let known = sizes[path]
        do throws(SMBError) {
            return try pool.read(path, offset: offset, length: length, plan: plan, size: known)
        } catch {
            sizes[path] = nil
            // The size it was listed with may be stale: once more, looking
            // it up.
            if known != nil, !error.disconnected || error.message == SMBConnection.sizeChanged,
               let data = try? pool.read(path, offset: offset, length: length, plan: plan) {
                return data
            }
            onError?(error)
            throw FileSystemError(.read, name: file.lastPathComponent, code: error.code)
        }
    }

    private func call<T>(_ operation: FileSystemError.Operation, _ url: URL,
                         _ body: (SMBConnection) throws(SMBError) -> T) throws(FileSystemError) -> T {
        do {
            return try pool.use { connection in try body(connection) }
        } catch let error as SMBError {
            onError?(error)
            throw FileSystemError(operation, name: url.lastPathComponent, code: error.code)
        } catch {
            throw FileSystemError(operation, name: url.lastPathComponent, code: EIO)
        }
    }
}

/// The transfer benchmark through PhotoX's own SMB client. Its scratch side
/// works only on the benchmark's own paths (`TransferBenchmark.isOwnPath`)
/// under `scratch`, a folder inside the share.
final class SMBTransferRoute: TransferRoute, @unchecked Sendable {
    let key = "direct"
    let pool: SMBPool
    let photos: any FileSystem
    let photoFolder: URL
    /// The scratch folder's path inside the share; nil: reads only (every
    /// scratch call refuses). Never the share's root.
    let scratch: String?

    let plan: SMBReadPlan
    /// Whether a file written in pieces is sized first (see
    /// `SMBPool.create`).
    let sizedFirst: Bool
    let label: String

    init(pool: SMBPool, photoPath: String, scratch: String?, plan: SMBReadPlan = .oneAtATime, sizedFirst: Bool = true,
         label: String = "Direct SMB") {
        self.pool = pool
        self.plan = plan
        self.sizedFirst = sizedFirst
        self.label = label
        photos = SMBFileSystem(pool: pool, plan: plan)
        photoFolder = SMBFileSystem.url(photoPath)
        self.scratch = scratch.flatMap(DirectSMBModel.cleanPath).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func full(_ path: String) throws -> String {
        guard let scratch, TransferBenchmark.isOwnPath(path, key: key) else {
            throw FileSystemError(.target, name: (path as NSString).lastPathComponent, code: EPERM)
        }
        return scratch + "/" + path
    }

    private func call<T>(_ operation: FileSystemError.Operation, _ path: String,
                         _ body: (SMBConnection, String) throws(SMBError) -> T) throws -> T {
        let full = try full(path)
        do {
            return try pool.use { connection in try body(connection, full) }
        } catch let error as SMBError {
            throw FileSystemError(operation, name: (path as NSString).lastPathComponent, code: error.code)
        }
    }

    func makeFolder(_ path: String) throws {
        try call(.create, path) { connection, full throws(SMBError) in try connection.makeFolder(full) }
    }

    func names(inScratch path: String) throws -> [String] {
        try call(.list, path) { connection, full throws(SMBError) in try connection.list(full).map(\.name) }
    }

    /// Temp file written (in pieces, as `plan` says), flushed and closed,
    /// then renamed to `name` (never over anything). SMB has no folder
    /// flush here: none is timed.
    func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
        let temp = "\(folder)/\(ExportName.temp(for: name, run: run))"
        let clock = { ProcessInfo.processInfo.systemUptime }
        var t = clock()
        do {
            let target = try self.full(temp)
            do throws(SMBError) { try pool.create(target, data: data, plan: plan, sizedFirst: sizedFirst) } catch {
                throw FileSystemError(.write, name: (temp as NSString).lastPathComponent, code: error.code)
            }
        } catch {
            try? removeFile(temp)
            throw error
        }
        let writeMs = (clock() - t) * 1000
        t = clock()
        do {
            try call(.rename, temp) { connection, full throws(SMBError) in
                try connection.rename(full, to: (full as NSString).deletingLastPathComponent + "/" + name)
            }
        } catch {
            try? removeFile(temp)
            throw error
        }
        return TransferExportSteps(writeMs: writeMs, renameMs: (clock() - t) * 1000, syncMs: nil)
    }

    func read(scratch path: String) throws -> Data {
        let full = try full(path)
        do throws(SMBError) {
            return try pool.read(full, plan: plan)
        } catch {
            throw FileSystemError(.read, name: (path as NSString).lastPathComponent, code: error.code)
        }
    }

    func removeFile(_ path: String) throws {
        try call(.remove, path) { connection, full throws(SMBError) in try connection.removeFile(full) }
    }

    func removeFolder(_ path: String) throws {
        try call(.remove, path) { connection, full throws(SMBError) in try connection.removeFolder(full) }
    }
}

/// The sidecar write side over direct SMB, for Labs' sidecar save test
/// only: it opens a folder for writing only inside the benchmark's own run
/// folders in the scratch folder (`TransferBenchmark.isOwnPath` under
/// `scratch`), never next to photos (CLAUDE.md invariant 5, the Labs
/// benchmark exception). The app's real `SidecarWriter` and
/// `SidecarWriteQueue` run on it unchanged.
final class SMBSidecarFileSystem: SidecarFileSystem, @unchecked Sendable {
    let pool: SMBPool
    /// The scratch folder's path inside the share (never its root).
    let scratch: String
    private let reads: SMBFileSystem
    /// This share on this server: every write checks the folder is still
    /// on it. Never shown or logged.
    let identity: VolumeIdentity

    init?(pool: SMBPool, scratch: String) {
        guard let clean = DirectSMBModel.cleanPath(scratch), !clean.isEmpty else { return nil }
        self.pool = pool
        self.scratch = clean
        reads = SMBFileSystem(pool: pool)
        let server = pool.server
        identity = VolumeIdentity(kind: .shareSource,
                                  value: "photox-smb://\(server.host.lowercased()):\(server.port)/\(server.share.lowercased())")
    }

    func names(in folder: URL) throws(FileSystemError) -> [String] { try reads.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try reads.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try reads.read(file, offset: offset, length: length)
    }

    /// A folder inside one of the benchmark's own run folders (or one).
    func writable(_ path: String) -> Bool {
        guard path.hasPrefix(scratch + "/") else { return false }
        return TransferBenchmark.isOwnPath(String(path.dropFirst(scratch.count + 1)), key: "direct")
    }

    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? {
        writable(SMBFileSystem.path(folder)) ? identity : nil
    }

    func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
        guard volume == identity else { throw FileSystemError(.volume, name: folder.lastPathComponent, code: ENODEV) }
        let path = SMBFileSystem.path(folder)
        guard writable(path) else { throw FileSystemError(.open, name: folder.lastPathComponent, code: EPERM) }
        // There, and a folder.
        let entry: SMBEntry
        do {
            entry = try pool.use { try $0.stat(path) }
        } catch {
            throw FileSystemError(.open, name: folder.lastPathComponent, code: DirectSMBModel.smb(error).code)
        }
        guard entry.isDirectory else { throw FileSystemError(.open, name: folder.lastPathComponent, code: ENOTDIR) }
        return try body(SMBSidecarFolder(pool: pool, path: path))
    }
}

/// A folder open for sidecar writes over direct SMB: every call is one
/// request (or one compound) on a pooled connection, on a name inside
/// `path`, and only on `SidecarName.isWritable` names (any plain name for
/// `fingerprint`).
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
            throw DirectSMBModel.smb(error)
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
