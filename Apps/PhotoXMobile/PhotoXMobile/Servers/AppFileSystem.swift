import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSMB

/// The app's one file system: file URLs (cards, Files folders, this
/// device) go to `LocalFileSystem` unchanged; folders on saved servers
/// (`SMBLocation` URLs) go through PhotoX's own SMB client. The indexer,
/// image pipeline, write queue and exporter don't know the difference.
final class AppFileSystem: SidecarFileSystem, ExportFileSystem, @unchecked Sendable {
    let local = LocalFileSystem()
    let servers: SMBServers

    init(servers: SMBServers) {
        self.servers = servers
    }

    private static func location(_ url: URL, _ operation: FileSystemError.Operation) throws(FileSystemError) -> SMBLocation? {
        guard SMBLocation.isServerURL(url) else { return nil }
        guard let location = SMBLocation(url) else { throw FileSystemError(operation, name: url.lastPathComponent, code: EINVAL) }
        return location
    }

    // MARK: Reads

    func names(in folder: URL) throws(FileSystemError) -> [String] {
        guard let location = try Self.location(folder, .list) else { return try local.names(in: folder) }
        return try onServer(location, .list) { try $0.fileSystem.names(in: SMBFileSystem.url(location.path)) }
    }

    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        guard let location = try Self.location(file, .attributes) else { return try local.fingerprint(of: file) }
        return try onServer(location, .attributes) { try $0.fileSystem.fingerprint(of: SMBFileSystem.url(location.path)) }
    }

    func entry(_ url: URL) throws(FileSystemError) -> FolderEntry {
        guard let location = try Self.location(url, .attributes) else { return try local.entry(url) }
        return try onServer(location, .attributes) { try $0.fileSystem.entry(SMBFileSystem.url(location.path)) }
    }

    func entries(in folder: URL) throws(FileSystemError) -> [FolderEntry]? {
        guard let location = try Self.location(folder, .list) else { return try local.entries(in: folder) }
        return try onServer(location, .list) { try $0.fileSystem.entries(in: SMBFileSystem.url(location.path)) }
    }

    func listing(in folder: URL) throws(FileSystemError) -> FolderListing {
        guard let location = try Self.location(folder, .list) else { return try local.listing(in: folder) }
        return try onServer(location, .list) { try $0.fileSystem.listing(in: SMBFileSystem.url(location.path)) }
    }

    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        guard let location = try Self.location(file, .read) else { return try local.read(file, offset: offset, length: length) }
        return try onServer(location, .read) {
            try $0.fileSystem.read(SMBFileSystem.url(location.path), offset: offset, length: length)
        }
    }

    /// The bytes of a video on a saved server, for playing it.
    func videoBytes(_ file: URL) throws(FileSystemError) -> any VideoBytes {
        guard let location = try Self.location(file, .read) else { return FileSystemVideoBytes(file, using: local) }
        return ServerVideoBytes(location, self)
    }

    /// Each connection keeps the file open once it has read of it.
    private final class ServerVideoBytes: VideoBytes, @unchecked Sendable {
        private let location: SMBLocation
        private let fs: AppFileSystem
        private let lock = NSLock()
        private var open: [ObjectIdentifier: SMBFileReader] = [:]
        private var closed = false

        init(_ location: SMBLocation, _ fs: AppFileSystem) {
            self.location = location
            self.fs = fs
        }

        /// Blocks while both connections are busy.
        func read(offset: Int64, length: Int) throws(FileSystemError) -> Data {
            try fs.onServer(location, .read) { share in
                try share.streams.use { connection in
                    // Closed while this waited (a new password or address):
                    // never a sign-in with the old one.
                    if share.isClosed { throw FileSystemError(.read, name: location.name, code: EAGAIN) }
                    let reader = try lock.withLock {
                        // (Connections made anew, after an edit: their own.)
                        if closed { throw FileSystemError(.read, name: location.name, code: ECANCELED) }
                        let known = open[ObjectIdentifier(connection)] ?? SMBFileReader(location.path, on: connection)
                        open[ObjectIdentifier(connection)] = known
                        return known
                    }
                    let data = try Self.read(reader, offset, length)
                    if lock.withLock({ closed }) { reader.close() }
                    return data
                }
            }
        }

        /// A connection the server has no room for is video's trouble alone:
        /// it never pauses the server for saves, as one of theirs would.
        private static func read(_ reader: SMBFileReader, _ offset: Int64, _ length: Int) throws -> Data {
            do {
                return try reader.read(offset: offset, length: length)
            } catch where error.operation == "connect" && error.disconnected && !error.isNotTheSameServer {
                throw FileSystemError(.read, name: "", code: error.code)
            }
        }

        func close() {
            let readers = lock.withLock { closed = true; defer { open = [:] }; return Array(open.values) }
            guard !readers.isEmpty else { return }
            // Waits for a read in progress: never on the caller's thread.
            DispatchQueue.global(qos: .utility).async { for reader in readers { reader.close() } }
        }
    }

    /// `body` on the location's share, with typed errors.
    private func onServer<T>(_ location: SMBLocation, _ operation: FileSystemError.Operation,
                             _ body: (SMBServers.Share) throws -> T) throws(FileSystemError) -> T {
        do {
            return try servers.call(location, operation, body)
        } catch let error as FileSystemError {
            throw error
        } catch {
            throw FileSystemError(operation, name: location.name, code: SMBSupport.smb(error).code)
        }
    }

    // MARK: Sidecar writes

    /// A server folder's identity is the saved server and share (fixed:
    /// nothing to read), unless another server is known to answer at its
    /// address. Every write checks the connection itself.
    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? {
        guard let location = try Self.location(folder, .volume) else { return try local.volumeIdentity(of: folder) }
        guard servers.server(location.server) != nil, !servers.isNotTheSame(location.server) else { return nil }
        return SMBServers.identity(location)
    }

    /// The folder on its server, after checking it's still the server and
    /// share the shoot was opened on (SR11: every connection also refuses
    /// another server). Every call then goes through `SMBSidecarFolder` on
    /// the share's own write connection, touching only sidecar names.
    func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
        guard let location = try Self.location(folder, .open) else { return try local.withFolder(folder, on: volume, body) }
        // Only another server (or another share) is "not this volume"; a
        // connection that can't be made now is a passing failure (`.open`).
        guard try servers.liveIdentity(location, .open) == volume else { throw FileSystemError.wrongVolume(folder) }
        return try servers.call(location, .open) { share in
            let pool = share.writes
            if !location.path.isEmpty {
                let found: SMBEntry
                do {
                    found = try pool.use { try $0.stat(location.path) }
                } catch {
                    let smb = SMBSupport.smb(error)
                    let gone = smb.status == SMBStatus.objectNameNotFound || smb.status == SMBStatus.objectPathNotFound
                    throw FileSystemError(.open, name: location.name, code: gone && !smb.disconnected ? ENOENT : smb.code)
                }
                guard found.isDirectory else { throw FileSystemError(.open, name: location.name, code: ENOTDIR) }
            }
            return try body(SMBSidecarFolder(pool: pool, path: location.path))
        }
    }

    // MARK: Export

    /// One folder: two server folders by their URL; a server folder and a
    /// share mounted by the Files app when Files names the same host and
    /// share and the same path in it (SR10: when it doesn't, the writer's
    /// check of each sidecar on disk still catches a change made through
    /// the other route); local folders as always.
    func isSameFolder(_ target: URL, as source: URL) -> Bool {
        let a = SMBLocation(target), b = SMBLocation(source)
        if let a, let b { return sameServerFolder(a, b) }
        if let place = a ?? b { return filesShare(a == nil ? target : source, is: place) }
        if SMBLocation.isServerURL(target) || SMBLocation.isServerURL(source) { return false }
        return local.isSameFolder(target, as: source)
    }

    /// The same, also when `target` is anywhere inside `source`.
    func isFolder(_ target: URL, in source: URL) -> Bool {
        let a = SMBLocation(target), b = SMBLocation(source)
        if let a, let b { return sameServerFolder(a, b, orInside: true) }
        if let place = a ?? b { return filesShare(a == nil ? target : source, is: place, orInside: a == nil ? .folder : .place) }
        if SMBLocation.isServerURL(target) || SMBLocation.isServerURL(source) { return false }
        return local.isFolder(target, in: source)
    }

    /// Two server folders: the same saved server's, or two saved servers
    /// that are one machine (the same pinned ID, or the same address), with
    /// the same share and path, ignoring case (`orInside`: or `a` inside
    /// `b`). Refusing too much is fine.
    private func sameServerFolder(_ a: SMBLocation, _ b: SMBLocation, orInside: Bool = false) -> Bool {
        guard a.share.lowercased() == b.share.lowercased(),
              Self.isPath(a.path.lowercased(), b.path.lowercased(), orInside: orInside) else { return false }
        if a.server == b.server { return true }
        guard let one = servers.server(a.server), let other = servers.server(b.server) else { return false }
        if let id = one.serverID, id == other.serverID { return true }
        return one.host.lowercased() == other.host.lowercased() && one.port == other.port
    }

    /// `path` is `other`, or a path inside it; "" is the share's top level.
    private static func isPath(_ path: String, _ other: String, orInside: Bool) -> Bool {
        path == other || orInside && (other.isEmpty || path.hasPrefix(other + "/"))
    }

    /// Which of the two may be inside the other.
    enum Inside { case neither, folder, place }

    /// Whether `folder`, on a share the Files app mounted, is `place`.
    private func filesShare(_ folder: URL, is place: SMBLocation, orInside: Inside = .neither) -> Bool {
        guard folder.isFileURL, let server = servers.server(place.server) else { return false }
        var s = statfs()
        guard statfs(folder.path, &s) == 0, s.f_flags & UInt32(MNT_LOCAL) == 0 else { return false }
        let source = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let mountPoint = withUnsafeBytes(of: &s.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return Self.sameShare(mountSource: source, mountPoint: mountPoint, folder: folder.path,
                              host: server.host, place: place, orInside: orInside)
    }

    /// The Files mount (`smb://user@host/share` at `mountPoint`) holding
    /// `folder` is `place` on a server reached as `host`: the same host as
    /// typed, share and path, ignoring case.
    static func sameShare(mountSource: String, mountPoint: String, folder: String, host: String, place: SMBLocation,
                          orInside: Inside = .neither) -> Bool {
        guard let mount = FolderDetails.mountSource(mountSource), let share = mount.share else { return false }
        func clean(_ path: String) -> String { path.split(separator: "/").joined(separator: "/").lowercased() }
        let base = clean(mountPoint), full = clean(folder)
        guard full == base || full.hasPrefix(base + "/") else { return false }
        let inside = full == base ? "" : String(full.dropFirst(base.count + 1))
        let shareParts = clean(share).split(separator: "/").map(String.init)
        // A mount of a folder inside the share: its path comes first.
        let mounted = shareParts.dropFirst().joined(separator: "/")
        let path = [mounted, inside].filter { !$0.isEmpty }.joined(separator: "/")
        guard mount.server.lowercased() == host.lowercased(), shareParts.first == place.share.lowercased() else { return false }
        return switch orInside {
        case .neither: path == clean(place.path)
        case .folder: isPath(path, clean(place.path), orInside: true)
        case .place: isPath(clean(place.path), path, orInside: true)
        }
    }

    /// Export into a folder on a saved server (SR18), on connections of
    /// its own, never into the photos' own folder or one inside it; a
    /// local target as always.
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        // Every pair, local, server or mixed (a Files share and a server
        // folder, SR10), is refused here, the run's own gate.
        if isFolder(target, in: source) { throw FileSystemError.sameFolder(target) }
        guard let location = try Self.location(target, .target) else {
            let localSource = source.isFileURL ? source : URL(fileURLWithPath: "/", isDirectory: true).appending(path: UUID().uuidString)
            return try local.withExportFolder(target, from: localSource, body)
        }
        let (connection, pieces, plan) = try servers.exportConnections(location)
        defer {
            DispatchQueue.global(qos: .utility).async {
                connection.disconnect()
                pieces.disconnect()
            }
        }
        if !location.path.isEmpty {
            let found: SMBEntry
            do throws(SMBError) {
                found = try connection.stat(location.path)
            } catch {
                servers.note(location.server, code: error.code, error: error)
                throw FileSystemError(.open, name: location.name, code: error.code)
            }
            guard found.isDirectory else { throw FileSystemError(.open, name: location.name, code: ENOTDIR) }
        }
        return try body(SMBExportFolder(connection: connection, pieces: pieces, plan: plan, folder: location.path))
    }

    func isFolder(_ url: URL) -> Bool {
        guard let location = try? Self.location(url, .attributes) else { return local.isFolder(url) }
        return (try? onServer(location, .attributes) { share in
            try share.reads.use { try $0.stat(location.path).isDirectory }
        }) ?? false
    }
}
