import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSMB

/// PhotoXKit's read side over a saved server's connections (`SMBPool`), so
/// the app's own indexer and image loader run on it unchanged. URLs are
/// `photox-smb://direct/<path inside the share>`: never a server name, user
/// or password (`AppFileSystem` maps the app's `SMBLocation`s to them).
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

    func names(in folder: URL) throws(FileSystemError) -> [String] { try list(folder).map(\.name) }

    /// The listing holds every size and date: one request for the folder
    /// instead of one per file.
    func entries(in folder: URL) throws(FileSystemError) -> [FolderEntry]? { try list(folder).map(Self.entry) }

    private func list(_ folder: URL) throws(FileSystemError) -> [SMBEntry] {
        let path = Self.path(folder)
        let entries = try call(.list, folder) { (c: SMBConnection) throws(SMBError) in try c.list(path) }
        for entry in entries where !entry.isDirectory && SMBSupport.isPhoto(entry.name) {
            sizes[path.isEmpty ? entry.name : path + "/" + entry.name] = entry.size
        }
        return entries
    }

    private static func entry(_ entry: SMBEntry) -> FolderEntry {
        FolderEntry(FileFingerprint(name: entry.name, size: entry.size, modificationTimeNanos: FileFingerprint.nanos(entry.modified)),
                    isFolder: entry.isDirectory)
    }

    func isFolder(_ url: URL) -> Bool { (try? entry(url))?.isFolder ?? false }

    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try entry(file).fingerprint }

    func entry(_ file: URL) throws(FileSystemError) -> FolderEntry {
        try call(.attributes, file) { (c: SMBConnection) throws(SMBError) in
            var entry = try c.stat(Self.path(file))
            if SMBSupport.isPhoto(file.lastPathComponent) { sizes[Self.path(file)] = entry.size }
            entry.name = file.lastPathComponent
            return Self.entry(entry)
        }
    }

    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let path = Self.path(file)
        // Not a photo (a sidecar, small, and it changes): one plain read.
        guard SMBSupport.isPhoto(file.lastPathComponent) else {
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
