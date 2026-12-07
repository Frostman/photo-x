import Foundation
import PhotoXFiles
import PhotoXModel
import Synchronization

/// An in-memory `FileSystem` for tests: files are added by path, every call
/// is counted, and any path can be made to fail. Differences from
/// `LocalFileSystem`: folders exist only through their files, so listing an
/// empty or unknown folder (or a file) throws `ENOENT`. The fault-injecting write
/// side (pulled card, failed rename, full volume) joins it with the sidecar
/// writer.
public final class MemoryFileSystem: FileSystem {
    public struct File: Sendable {
        public var data: Data
        public var modificationTimeNanos: Int64
    }

    public struct Counts: Equatable, Sendable {
        public var listings = 0
        public var attributeLookups = 0
        /// Reads per file name.
        public var reads: [String: Int] = [:]
        /// Bytes returned per file name.
        public var bytesRead: [String: Int] = [:]
    }

    private struct State {
        var files: [String: File] = [:]
        var failures: [String: FileSystemError] = [:]
        var counts = Counts()
    }

    private let state = Mutex(State())

    public init() {}

    /// Adds or replaces a file. Its folder exists implicitly.
    public func add(_ path: String, data: Data = Data(), modificationTimeNanos: Int64 = 1_700_000_000_000_000_000) {
        state.withLock { $0.files[Self.normalized(path)] = File(data: data, modificationTimeNanos: modificationTimeNanos) }
    }

    /// Makes every call on `path` (a file or a folder) throw `error`.
    public func fail(_ path: String, with error: FileSystemError) {
        state.withLock { $0.failures[Self.normalized(path)] = error }
    }

    public var counts: Counts { state.withLock { $0.counts } }

    public func names(in folder: URL) throws(FileSystemError) -> [String] {
        let dir = Self.normalized(folder.path)
        let result: Result<[String], FileSystemError> = state.withLock { s in
            s.counts.listings += 1
            if let error = s.failures[dir] { return .failure(error) }
            let prefix = dir == "/" ? "/" : dir + "/"
            var names = Set<String>()
            for path in s.files.keys where path.hasPrefix(prefix) {
                let rest = path.dropFirst(prefix.count)
                names.insert(String(rest.prefix { $0 != "/" }))
            }
            if names.isEmpty { return .failure(FileSystemError(.list, name: folder.lastPathComponent, code: ENOENT)) }
            return .success(Array(names))
        }
        return try result.get()
    }

    public func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        let path = Self.normalized(file.path)
        let result: Result<FileFingerprint, FileSystemError> = state.withLock { s in
            s.counts.attributeLookups += 1
            if let error = s.failures[path] { return .failure(error) }
            guard let f = s.files[path] else {
                return .failure(FileSystemError(.attributes, name: file.lastPathComponent, code: ENOENT))
            }
            return .success(FileFingerprint(name: file.lastPathComponent, size: Int64(f.data.count),
                                            modificationTimeNanos: f.modificationTimeNanos))
        }
        return try result.get()
    }

    public func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        precondition(offset >= 0 && length >= 0, "negative offset or length")
        let path = Self.normalized(file.path)
        let name = file.lastPathComponent
        let result: Result<Data, FileSystemError> = state.withLock { s in
            s.counts.reads[name, default: 0] += 1
            if let error = s.failures[path] { return .failure(error) }
            guard let f = s.files[path] else { return .failure(FileSystemError(.open, name: name, code: ENOENT)) }
            let start = Int(min(offset, Int64(f.data.count)))
            let end = start + min(length, f.data.count - start)
            let slice = Data(f.data[f.data.startIndex + start ..< f.data.startIndex + end])
            s.counts.bytesRead[name, default: 0] += slice.count
            return .success(slice)
        }
        return try result.get()
    }

    private static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}
