import Darwin
import Foundation
import PhotoXFiles

/// The transfer benchmark through folders picked in Files: the Files app's
/// own SMB client for a share, reached with the app's real code. Reads use
/// `LocalFileSystem` with the page cache off (as Labs' benchmark does), so
/// a repeat read isn't served from memory. Exports go through the
/// exporter's own `withExportFolder` (temp file, flush, rename, folder
/// flush). The caller holds the folders' security-scoped access.
public final class LocalTransferRoute: TransferRoute, @unchecked Sendable {
    public let label: String
    public let key: String
    public let photoFolder: URL
    /// Nil: reads only (every scratch call refuses).
    public let scratch: URL?
    public let photos: any FileSystem
    private let fs = LocalFileSystem(uncachedReads: true)

    public init(photoFolder: URL, scratch: URL?, label: String = "Files", key: String = "files") {
        self.photoFolder = photoFolder
        self.scratch = scratch
        self.label = label
        self.key = key
        photos = fs
    }

    private func url(_ path: String) throws -> URL {
        guard let scratch, TransferBenchmark.isOwnPath(path, key: key) else {
            throw FileSystemError(.target, name: (path as NSString).lastPathComponent, code: EPERM)
        }
        return scratch.appending(path: path)
    }

    public func makeFolder(_ path: String) throws {
        let url = try url(path)
        guard mkdir(url.path, 0o755) == 0 else { throw FileSystemError(.create, name: url.lastPathComponent, code: errno) }
    }

    public func names(inScratch path: String) throws -> [String] {
        try fs.names(in: url(path))
    }

    public func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
        let target = try url(folder)
        let clock = { ProcessInfo.processInfo.systemUptime }
        return try fs.withExportFolder(target, from: photoFolder) { exportFolder in
            var t = clock()
            let writer = try exportFolder.begin(name)
            do {
                var offset = 0
                while offset < data.count {
                    let end = min(offset + 8 * 1024 * 1024, data.count)
                    try writer.write(data.subdata(in: offset ..< end))
                    offset = end
                }
                try writer.finish(modificationTimeNanos: Int64(Date().timeIntervalSince1970 * 1e9))
            } catch {
                writer.close()
                try? exportFolder.removeTemp(for: name)
                throw error
            }
            let writeMs = (clock() - t) * 1000
            t = clock()
            guard try exportFolder.commit(name, replacing: false) == .created else {
                try? exportFolder.removeTemp(for: name)
                throw FileSystemError(.rename, name: name, code: EEXIST)
            }
            let renameMs = (clock() - t) * 1000
            t = clock()
            try exportFolder.sync()
            return TransferExportSteps(writeMs: writeMs, renameMs: renameMs, syncMs: (clock() - t) * 1000)
        }
    }

    public func read(scratch path: String) throws -> Data {
        try fs.read(url(path), offset: 0, length: .max)
    }

    public func removeFile(_ path: String) throws {
        let url = try url(path)
        guard unlink(url.path) == 0 else { throw FileSystemError(.remove, name: url.lastPathComponent, code: errno) }
    }

    public func removeFolder(_ path: String) throws {
        let url = try url(path)
        guard rmdir(url.path) == 0 else { throw FileSystemError(.remove, name: url.lastPathComponent, code: errno) }
    }
}
