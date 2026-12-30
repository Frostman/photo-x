import Foundation
import PhotoXFiles
import PhotoXModel
import Synchronization

/// An in-memory file system for tests: files are added by path, every call
/// is counted, and any path can be made to fail. Folders exist only through
/// their files, so listing an empty or unknown folder (or a file) throws
/// `ENOENT`.
///
/// The write side models a card closely enough to test the sidecar writer:
/// - **Durability:** `pull()` keeps only what a real card would still hold:
///   file contents that were flushed, under names the folder flush made
///   durable. Files added with `add` are durable.
/// - **Faults:** `failNext` makes the next matching write-side call throw;
///   `killAfter` lets one call happen and then throws `Killed`, as if the
///   app died right after it.
/// - **Volumes:** each folder has a volume identity (`setVolume`), checked
///   by `withFolder`.
/// - **Quirks:** case-insensitive names, and volumes that can't rename
///   exclusively (`ENOTSUP`, as on cards and Files-app shares).
public final class MemoryFileSystem: SidecarFileSystem, @unchecked Sendable {
    public struct File: Sendable, Equatable {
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
        /// Write-side calls, in order: "create .A.xmp.photox-next", "rename …", "sync", …
        public var writeSteps: [String] = []
    }

    /// Thrown by `killAfter`: the step happened, then the app "died".
    public struct Killed: Error, Equatable {}

    /// Holds a write-side call until released (see `hold`).
    public final class Gate: @unchecked Sendable {
        fileprivate let reached = DispatchSemaphore(value: 0)
        fileprivate let proceed = DispatchSemaphore(value: 0)
        /// Waits until the held call has started.
        public func reached() async {
            let r = reached
            await Task.detached { Gate.block(r) }.value
        }
        private static func block(_ s: DispatchSemaphore) { s.wait() }
        public func release() { proceed.signal() }
    }

    private enum Hook {
        case gate(Gate)
        case action(@Sendable (MemoryFileSystem) -> Void)
    }

    private let hooks = Mutex<[(FileSystemError.Operation, Hook)]>([])

    /// The next write-side call of `operation` waits (before it happens)
    /// until the returned gate is released.
    public func hold(_ operation: FileSystemError.Operation) -> Gate {
        let gate = Gate()
        hooks.withLock { $0.append((operation, .gate(gate))) }
        return gate
    }

    /// Runs `action` right before the next write-side call of `operation`
    /// (e.g. another app creating the sidecar just before a rename).
    public func beforeNext(_ operation: FileSystemError.Operation, _ action: @escaping @Sendable (MemoryFileSystem) -> Void) {
        hooks.withLock { $0.append((operation, .action(action))) }
    }

    private func runHook(_ op: FileSystemError.Operation) {
        let hook = hooks.withLock { list -> Hook? in
            guard let i = list.firstIndex(where: { $0.0 == op }) else { return nil }
            return list.remove(at: i).1
        }
        switch hook {
        case .gate(let g)?:
            g.reached.signal()
            g.proceed.wait()
        case .action(let a)?:
            a(self)
        case nil:
            break
        }
    }

    public static let defaultVolume = VolumeIdentity(kind: .volumeUUID, value: "MEMORY-VOLUME-1")

    fileprivate struct Fault {
        var operation: FileSystemError.Operation
        var name: String?
        var code: Int32
        var kill: Bool
        /// The call happens, then throws `code` (a reply lost after the
        /// server did it).
        var after = false
    }

    fileprivate struct State {
        var files: [String: File] = [:]
        var durable: [String: File] = [:]
        var synced: Set<String> = []
        var failures: [String: FileSystemError] = [:]
        var faults: [Fault] = []
        var volumes: [String: VolumeIdentity] = [:]
        var counts = Counts()
        var clock: Int64 = 1_700_000_000_000_000_000
    }

    private let state = Mutex(State())

    /// Names differ only in case → same file (as on exFAT and APFS by default).
    public let caseInsensitive: Bool
    /// `rename(replacing: false)` fails with `ENOTSUP` (cards, Files-app SMB).
    public let exclusiveRenameSupported: Bool
    /// `F_FULLFSYNC` unsupported: flushes report `.fsyncOnly`.
    public let fullSyncSupported: Bool

    public init(caseInsensitive: Bool = false, exclusiveRenameSupported: Bool = true, fullSyncSupported: Bool = true) {
        self.caseInsensitive = caseInsensitive
        self.exclusiveRenameSupported = exclusiveRenameSupported
        self.fullSyncSupported = fullSyncSupported
    }

    // MARK: Test controls

    /// Adds or replaces a durable file. Its folder exists implicitly.
    public func add(_ path: String, data: Data = Data(), modificationTimeNanos: Int64 = 1_700_000_000_000_000_000) {
        state.withLock {
            let p = Self.normalized(path)
            let f = File(data: data, modificationTimeNanos: modificationTimeNanos)
            $0.files[p] = f
            $0.durable[p] = f
            $0.synced.insert(p)
        }
    }

    /// Removes a file, durably (another app or a card's own rename deleting it).
    public func delete(_ path: String) {
        state.withLock {
            let p = Self.normalized(path)
            $0.files[p] = nil
            $0.durable[p] = nil
            $0.synced.remove(p)
        }
    }

    /// Makes every call on `path` (a file or a folder) throw `error`.
    public func fail(_ path: String, with error: FileSystemError) {
        state.withLock { $0.failures[Self.normalized(path)] = error }
    }

    public func clearFailures() {
        state.withLock { $0.failures = [:] }
    }

    /// The next write-side call of `operation` (on `name`, if given) throws `code`.
    public func failNext(_ operation: FileSystemError.Operation, name: String? = nil, code: Int32) {
        state.withLock { $0.faults.append(Fault(operation: operation, name: name, code: code, kill: false)) }
    }

    /// The next write-side call of `operation` (on `name`, if given) happens,
    /// then throws `code`: its reply was lost (a NAS timing out after it
    /// created the file).
    public func failAfter(_ operation: FileSystemError.Operation, name: String? = nil, code: Int32) {
        state.withLock { $0.faults.append(Fault(operation: operation, name: name, code: code, kill: false, after: true)) }
    }

    /// The next write-side call of `operation` (on `name`, if given) happens,
    /// then throws `Killed`.
    public func killAfter(_ operation: FileSystemError.Operation, name: String? = nil) {
        state.withLock { $0.faults.append(Fault(operation: operation, name: name, code: 0, kill: true)) }
    }

    public func setVolume(_ volume: VolumeIdentity, for folder: String) {
        state.withLock { $0.volumes[Self.normalized(folder)] = volume }
    }

    /// The card is pulled (and put back): only durable state remains.
    public func pull() {
        state.withLock {
            $0.files = $0.durable
            $0.synced = Set($0.durable.keys)
        }
    }

    public var counts: Counts { state.withLock { $0.counts } }

    /// The file's current bytes, or nil.
    public func contents(_ path: String) -> Data? {
        state.withLock { s in Self.key(Self.normalized(path), in: s, caseInsensitive: caseInsensitive).flatMap { s.files[$0]?.data } }
    }

    /// Every file path, sorted.
    public var paths: [String] { state.withLock { $0.files.keys.sorted() } }

    // MARK: Read side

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
            if names.isEmpty { return .failure(FileSystemError(.list, name: folder.lastPathComponent, code: s.files[dir] == nil ? ENOENT : ENOTDIR)) }
            return .success(Array(names))
        }
        return try result.get()
    }

    public func listing(in folder: URL) throws(FileSystemError) -> FolderListing {
        let names = try names(in: folder), dir = Self.normalized(folder.path)
        return state.withLock { s in
            let prefix = dir == "/" ? "/" : dir + "/"
            return FolderListing(names: names, folders: Set(names.filter { s.files[prefix + $0] == nil }),
                                 device: s.volumes[dir].map { Int32(truncatingIfNeeded: $0.value.hashValue) } ?? 0)
        }
    }

    public func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        let path = Self.normalized(file.path)
        let ci = caseInsensitive
        let result: Result<FileFingerprint, FileSystemError> = state.withLock { s in
            s.counts.attributeLookups += 1
            if let error = s.failures[path] { return .failure(error) }
            guard let key = Self.key(path, in: s, caseInsensitive: ci), let f = s.files[key] else {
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
        let ci = caseInsensitive
        let result: Result<Data, FileSystemError> = state.withLock { s in
            s.counts.reads[name, default: 0] += 1
            if let error = s.failures[path] { return .failure(error) }
            guard let key = Self.key(path, in: s, caseInsensitive: ci), let f = s.files[key] else {
                return .failure(FileSystemError(.open, name: name, code: ENOENT))
            }
            let start = Int(min(offset, Int64(f.data.count)))
            let end = start + min(length, f.data.count - start)
            let slice = Data(f.data[f.data.startIndex + start ..< f.data.startIndex + end])
            s.counts.bytesRead[name, default: 0] += slice.count
            return .success(slice)
        }
        return try result.get()
    }

    // MARK: Write side

    public func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? {
        let dir = Self.normalized(folder.path)
        return try state.withLock { s throws(FileSystemError) in
            if let error = s.failures[dir] { throw error }
            return s.volumes[dir] ?? Self.defaultVolume
        }
    }

    public func withFolder<T>(_ folder: URL, on volume: VolumeIdentity,
                              _ body: (any SidecarFolder) throws -> T) throws -> T {
        let dir = Self.normalized(folder.path)
        try state.withLock { s throws(FileSystemError) in
            if let error = s.failures[dir] { throw error }
            guard (s.volumes[dir] ?? Self.defaultVolume) == volume else { throw FileSystemError.wrongVolume(folder) }
        }
        return try body(MemorySidecarFolder(fs: self, folder: dir))
    }

    fileprivate func perform<T>(_ op: FileSystemError.Operation, _ name: String, folder: String,
                                _ change: (inout State, _ path: String) throws(FileSystemError) -> T) throws -> T {
        guard SidecarName.isWritable(name) else { throw FileSystemError(op, name: name, code: EPERM) }
        runHook(op)
        let ci = caseInsensitive
        let outcome: Result<(T, Bool), any Error> = state.withLock { s in
            s.counts.writeSteps.append("\(op.rawValue) \(name)")
            if let error = s.failures[folder] { return .failure(error) }
            var kill = false
            var failAfter: Int32?
            if let i = s.faults.firstIndex(where: { $0.operation == op && ($0.name == nil || $0.name == name) }) {
                let fault = s.faults.remove(at: i)
                if fault.after {
                    failAfter = fault.code
                } else if !fault.kill {
                    return .failure(FileSystemError(op, name: name, code: fault.code))
                } else {
                    kill = true
                }
            }
            let path = folder + "/" + name
            let resolved = Self.key(path, in: s, caseInsensitive: ci) ?? path
            do {
                let value = try change(&s, resolved)
                if let failAfter { return .failure(FileSystemError(op, name: name, code: failAfter)) }
                return .success((value, kill))
            } catch {
                return .failure(error)
            }
        }
        let (value, kill) = try outcome.get()
        if kill { throw Killed() }
        return value
    }

    fileprivate func statInFolder(_ name: String, folder: String) throws -> FileFingerprint? {
        let ci = caseInsensitive
        let result: Result<FileFingerprint?, FileSystemError> = state.withLock { s in
            s.counts.writeSteps.append("stat \(name)")
            if let error = s.failures[folder] { return .failure(error) }
            let path = folder + "/" + name
            if let error = s.failures[path] { return .failure(error) }
            guard let key = Self.key(path, in: s, caseInsensitive: ci), let f = s.files[key] else { return .success(nil) }
            return .success(FileFingerprint(name: name, size: Int64(f.data.count), modificationTimeNanos: f.modificationTimeNanos))
        }
        return try result.get()
    }

    fileprivate func syncFolder(_ folder: String) throws -> SyncLevel {
        let level: SyncLevel = fullSyncSupported ? .full : .fsyncOnly
        runHook(.sync)
        let outcome: Result<Bool, any Error> = state.withLock { s in
            s.counts.writeSteps.append("sync")
            if let error = s.failures[folder] { return .failure(error) }
            var kill = false
            if let i = s.faults.firstIndex(where: { $0.operation == .sync && $0.name == nil }) {
                let fault = s.faults.remove(at: i)
                if !fault.kill { return .failure(FileSystemError(.sync, name: ".", code: fault.code)) }
                kill = true
            }
            let prefix = folder + "/"
            for p in s.durable.keys where p.hasPrefix(prefix) && s.files[p] == nil { s.durable[p] = nil }
            for (p, f) in s.files where p.hasPrefix(prefix) && s.synced.contains(p) { s.durable[p] = f }
            return .success(kill)
        }
        if try outcome.get() { throw Killed() }
        return level
    }

    private static func key(_ path: String, in s: State, caseInsensitive: Bool) -> String? {
        if s.files[path] != nil || !caseInsensitive { return s.files[path] != nil ? path : nil }
        let lower = path.lowercased()
        return s.files.keys.first { $0.lowercased() == lower }
    }

    private static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

/// A folder of `MemoryFileSystem`, open for sidecar writes.
private final class MemorySidecarFolder: SidecarFolder {
    let fs: MemoryFileSystem
    let folder: String

    init(fs: MemoryFileSystem, folder: String) {
        self.fs = fs
        self.folder = folder
    }

    func read(_ name: String) throws -> Data? {
        try fs.perform(.read, name, folder: folder) { s, path in s.files[path]?.data }
    }

    func exists(_ name: String) throws -> Bool {
        try fs.perform(.attributes, name, folder: folder) { s, path in s.files[path] != nil }
    }

    /// Creates the file empty (`.create`), then writes and flushes it
    /// (`.write`): a fault on `.write` leaves an empty file behind, as a
    /// failed write on a real card can.
    func createNew(_ name: String, contents: Data) throws -> SyncLevel {
        try fs.perform(.create, name, folder: folder) { s, path throws(FileSystemError) in
            guard s.files[path] == nil else { throw FileSystemError(.create, name: name, code: EEXIST) }
            s.clock += 1_000_000
            s.files[path] = MemoryFileSystem.File(data: Data(), modificationTimeNanos: s.clock)
        }
        try fs.perform(.write, name, folder: folder) { s, path in
            s.files[path]?.data = contents
            s.synced.insert(path)
        }
        return fs.fullSyncSupported ? .full : .fsyncOnly
    }

    func rename(_ from: String, to: String, replacing: Bool) throws {
        let exclusiveOK = fs.exclusiveRenameSupported
        let folder = self.folder
        try fs.perform(.rename, to, folder: folder) { s, target throws(FileSystemError) in
            guard SidecarName.isWritable(from) else { throw FileSystemError(.rename, name: from, code: EPERM) }
            let source = folder + "/" + from
            guard let file = s.files[source] else { throw FileSystemError(.rename, name: from, code: ENOENT) }
            if !replacing {
                guard exclusiveOK else { throw FileSystemError(.rename, name: to, code: ENOTSUP) }
                if s.files[target] != nil { throw FileSystemError(.rename, name: to, code: EEXIST) }
            }
            let wasSynced = s.synced.contains(source)
            s.files[source] = nil
            s.synced.remove(source)
            s.files[target] = file
            if wasSynced { s.synced.insert(target) } else { s.synced.remove(target) }
        }
    }

    func remove(_ name: String) throws {
        guard SidecarName.isTemp(name) else { throw FileSystemError(.remove, name: name, code: EPERM) }
        try fs.perform(.remove, name, folder: folder) { s, path throws(FileSystemError) in
            guard s.files[path] != nil else { throw FileSystemError(.remove, name: name, code: ENOENT) }
            s.files[path] = nil
            s.synced.remove(path)
        }
    }

    func sync() throws -> SyncLevel {
        try fs.syncFolder(folder)
    }

    /// Read-only: logged as "stat <name>", never a hook or a fault.
    func fingerprint(of name: String) throws -> FileFingerprint? {
        try fs.statInFolder(name, folder: folder)
    }
}
