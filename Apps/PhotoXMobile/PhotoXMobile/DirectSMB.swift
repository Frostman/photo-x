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
            throw FileSystemError(.read, name: file.lastPathComponent, code: error.code)
        }
    }

    private func call<T>(_ operation: FileSystemError.Operation, _ url: URL,
                         _ body: (SMBConnection) throws(SMBError) -> T) throws(FileSystemError) -> T {
        do {
            return try pool.use { connection in try body(connection) }
        } catch let error as SMBError {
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
