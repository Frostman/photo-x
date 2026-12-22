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

    init(pool: SMBPool) {
        self.pool = pool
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
        try call(.list, folder) { (c: SMBConnection) throws(SMBError) in try c.list(Self.path(folder)).map(\.name) }
    }

    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        try call(.attributes, file) { (c: SMBConnection) throws(SMBError) in
            let entry = try c.stat(Self.path(file))
            return FileFingerprint(name: file.lastPathComponent, size: entry.size,
                                   modificationTimeNanos: Int64(entry.modified.timeIntervalSince1970 * 1e9))
        }
    }

    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try call(.read, file) { (c: SMBConnection) throws(SMBError) in try c.read(Self.path(file), offset: offset, length: length) }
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
    let label = "Direct SMB"
    let key = "direct"
    let pool: SMBPool
    let photos: any FileSystem
    let photoFolder: URL
    /// The scratch folder's path inside the share; nil: reads only (every
    /// scratch call refuses). Never the share's root.
    let scratch: String?

    init(pool: SMBPool, photoPath: String, scratch: String?) {
        self.pool = pool
        photos = SMBFileSystem(pool: pool)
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

    /// Temp file written, flushed and closed, then renamed to `name` (never
    /// over anything). SMB has no folder flush here: none is timed.
    func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
        let temp = "\(folder)/\(ExportName.temp(for: name, run: run))"
        let clock = { ProcessInfo.processInfo.systemUptime }
        var t = clock()
        do {
            try call(.write, temp) { connection, full throws(SMBError) in try connection.create(full, data: data) }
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
        try call(.read, path) { connection, full throws(SMBError) in try connection.read(full) }
    }

    func removeFile(_ path: String) throws {
        try call(.remove, path) { connection, full throws(SMBError) in try connection.removeFile(full) }
    }

    func removeFolder(_ path: String) throws {
        try call(.remove, path) { connection, full throws(SMBError) in try connection.removeFolder(full) }
    }
}
