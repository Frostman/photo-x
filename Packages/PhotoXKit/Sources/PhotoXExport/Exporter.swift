import Foundation
import PhotoXFiles
import PhotoXModel

/// Copies a plan's files from the shoot's folder into a target folder the
/// user picked. The originals are only read. Each file is written to its
/// temp name, flushed, given the original's modification time, then
/// renamed into place: a stopped or failed export never leaves a
/// half-written photo, and a file already there is replaced only when the
/// user chose that for its name.
public enum Exporter {
    /// What's in the target: its visible files (not folders), and export's
    /// temp files left by an interrupted run (never removed; shown).
    public struct Listing: Sendable, Equatable {
        public var files: [FileFingerprint]
        public var leftovers: [String]

        public init(files: [FileFingerprint], leftovers: [String]) {
            self.files = files
            self.leftovers = leftovers
        }
    }

    /// Lists `target` (read only). Hidden files and folders are left out;
    /// a file whose attributes can't be read is left out too.
    public static func list(_ target: URL, using fs: any FileSystem) throws(FileSystemError) -> Listing {
        var listing = Listing(files: [], leftovers: [])
        for name in try fs.names(in: target) {
            if ExportName.isTemp(name) {
                listing.leftovers.append(name)
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let url = target.appending(path: name, directoryHint: .notDirectory)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                  let print = try? fs.fingerprint(of: url) else { continue }
            listing.files.append(print)
        }
        return listing
    }

    public struct Progress: Sendable, Equatable {
        public var filesDone = 0
        public var filesTotal = 0
        public var bytesDone: Int64 = 0
        public var bytesTotal: Int64 = 0
        /// The file being copied.
        public var current: String?

        public init(filesDone: Int = 0, filesTotal: Int = 0, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, current: String? = nil) {
            self.filesDone = filesDone
            self.filesTotal = filesTotal
            self.bytesDone = bytesDone
            self.bytesTotal = bytesTotal
            self.current = current
        }
    }

    public struct Outcome: Sendable, Equatable {
        public var copied = 0
        public var bytes: Int64 = 0
        /// Copied over a different file of the same name, as the user chose.
        public var replaced = 0
        /// Already there unchanged.
        public var identical = 0
        /// Left alone: a different file of the same name the user chose to
        /// keep, or one that turned up while exporting.
        public var skipped: [String] = []
        public var stopped = false
        /// Why the export stopped early, for the page.
        public var failure: String?

        public init() {}
    }

    public struct ExportError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Copies `files` from `source` into `target`, except names in
    /// `identical` (already there, if they still are) and `keep` (different files the user
    /// keeps); names in `replace` go over the file there. Names compare
    /// ignoring case. `shouldStop` is asked before each file and between
    /// chunks; a stop removes the file in hand and ends there. The first
    /// error ends the export too, keeping what's done.
    public static func run(_ files: [PhotoFile], from source: URL, to target: URL,
                           identical: Set<String> = [], keep: Set<String> = [], replace: Set<String> = [],
                           read: any FileSystem, write: any ExportFileSystem, chunk: Int = 4 << 20,
                           progress: (Progress) -> Void = { _ in }, shouldStop: () -> Bool = { false }) -> Outcome {
        var outcome = Outcome()
        var state = Progress()
        do {
            // The target was read before Export was tapped: a file found
            // identical then is looked at again (by its names there, in any
            // case). One gone since is copied; one changed since is left
            // alone at once (it's never replaced unasked).
            var there: [String: [String]] = [:]
            if files.contains(where: { identical.contains($0.name.lowercased()) }) {
                for name in try write.names(in: target) { there[name.lowercased(), default: []].append(name) }
            }
            var queue: [PhotoFile] = []
            for file in files {
                let key = file.name.lowercased()
                if identical.contains(key) {
                    if shouldStop() {
                        outcome.stopped = true
                        break
                    }
                    switch try now(file, in: target, names: there[key] ?? [], write: write) {
                    case .same: outcome.identical += 1
                    case .changed: outcome.skipped.append(file.name)
                    case .gone: queue.append(file)
                    }
                } else if keep.contains(key) {
                    outcome.skipped.append(file.name)
                } else {
                    queue.append(file)
                }
            }
            if outcome.stopped {
                progress(state)
                return outcome
            }
            state = Progress(filesTotal: queue.count, bytesTotal: queue.reduce(0) { $0 + $1.fingerprint.size })
            progress(state)
            try write.withExportFolder(target, from: source) { folder in
                let free = try folder.availableBytes()
                guard state.bytesTotal <= free else {
                    throw ExportError(description: "Not enough space: it needs \(Self.size(state.bytesTotal)), and \(Self.size(free)) is free.")
                }
                do {
                for file in queue {
                    if shouldStop() {
                        outcome.stopped = true
                        break
                    }
                    state.current = file.name
                    progress(state)
                    let done = try copy(file, from: source, into: folder, at: target, replacing: replace.contains(file.name.lowercased()),
                                        read: read, write: write, chunk: chunk, state: &state, progress: progress, shouldStop: shouldStop)
                    switch done {
                    case .copied(let replaced):
                        outcome.copied += 1
                        outcome.bytes += file.fingerprint.size
                        if replaced { outcome.replaced += 1 }
                    case .taken:
                        outcome.skipped.append(file.name)
                    case .stopped:
                        outcome.stopped = true
                    }
                    if outcome.stopped { break }
                    state.filesDone += 1
                    progress(state)
                }
                } catch {
                    // What's done stays: flush it to the device before saying why.
                    try? folder.sync()
                    throw error
                }
                do {
                    try folder.sync()
                } catch {
                    throw ExportError(description: "The files were copied, but the drive didn’t confirm they’re saved (\(error)). Export again to check them.")
                }
            }
        } catch let error as FileSystemError where error.isSameFolder {
            outcome.failure = "That's the folder these photos are in. Choose another one."
        } catch let error as FileSystemError {
            outcome.failure = "Couldn't export: \(error)."
        } catch {
            outcome.failure = "\(error)"
        }
        state.current = nil
        progress(state)
        return outcome
    }

    private enum Now {
        case same, changed, gone
    }

    /// A file found identical, as it is in the target now under `names`
    /// (its name there in any case). Only a missing file is gone; any other
    /// error ends the export before anything is written.
    private static func now(_ file: PhotoFile, in target: URL, names: [String], write: any ExportFileSystem) throws(FileSystemError) -> Now {
        var found = false
        for name in names {
            do throws(FileSystemError) {
                let theirs = try write.fingerprint(of: target.appending(path: name, directoryHint: .notDirectory))
                if TargetCheck.same(file.fingerprint, theirs) { return .same }
                found = true
            } catch where error.code == ENOENT {
                continue
            }
        }
        return found ? .changed : .gone
    }

    private enum Copied {
        case copied(replaced: Bool)
        /// The name was taken (by a file that turned up meanwhile).
        case taken
        case stopped
    }

    private static func copy(_ file: PhotoFile, from source: URL, into folder: any ExportFolder, at target: URL, replacing: Bool,
                             read: any FileSystem, write: any ExportFileSystem, chunk: Int, state: inout Progress,
                             progress: (Progress) -> Void, shouldStop: () -> Bool) throws -> Copied {
        let url = source.appending(path: file.name, directoryHint: .notDirectory)
        let fresh = try read.fingerprint(of: url)
        // A sidecar may have been saved again since it was looked up: it's
        // copied as it is now. A photo's image never changes.
        guard fresh.size == file.fingerprint.size || file.role == .sidecar else { throw changed(file.name) }
        let writer = try folder.begin(file.name)
        do {
            var offset: Int64 = 0
            while offset < fresh.size {
                if shouldStop() {
                    writer.close()
                    try? folder.removeTemp(for: file.name)
                    return .stopped
                }
                let data = try read.read(url, offset: offset, length: chunk)
                if data.isEmpty { break }
                try writer.write(data)
                offset += Int64(data.count)
                state.bytesDone += Int64(data.count)
                progress(state)
            }
            guard offset == fresh.size else { throw changed(file.name) }
            try writer.finish(modificationTimeNanos: fresh.modificationTimeNanos)
            // Replaced only if a file was there to go over.
            let over = replacing && (try? write.fingerprint(of: target.appending(path: file.name, directoryHint: .notDirectory))) != nil
            if try folder.commit(file.name, replacing: replacing) { return .copied(replaced: over) }
            try? folder.removeTemp(for: file.name)
            return .taken
        } catch {
            writer.close()
            try? folder.removeTemp(for: file.name)
            throw error
        }
    }

    private static func changed(_ name: String) -> ExportError {
        ExportError(description: "\(name) changed since the folder was opened. Open the folder again to export it.")
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
