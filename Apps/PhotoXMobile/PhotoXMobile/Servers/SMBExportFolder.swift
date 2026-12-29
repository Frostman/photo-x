import Foundation
import PhotoXFiles
import PhotoXSMB

/// Export's target folder on a saved server (SR18), on connections of its
/// own for the whole export: one for the files, and as many as the server's
/// settings say for their pieces (`SMBPiecesWriter`). The same rules as a local target
/// (CLAUDE.md invariant 5, the Export exception): only `ExportName` names;
/// each file is written under this run's temp name, then renamed; an
/// existing file is replaced only when asked; only this run's temp files
/// are ever removed, and the old sidecar of a photo the user replaces.
final class SMBExportFolder: ExportFolder {
    let connection: SMBConnection
    private let pieces: SMBPool
    private let plan: SMBReadPlan
    /// The folder's path inside the share ("" for its top level).
    let folder: String
    let run: String

    init(connection: SMBConnection, pieces: SMBPool, plan: SMBReadPlan, folder: String, run: String = ExportName.newRun()) {
        self.connection = connection
        self.pieces = pieces
        self.plan = plan
        self.folder = folder
        self.run = run
    }

    private func full(_ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// A plain name only: no SMB separator ("\\") or stream (":") either.
    private func check(_ operation: FileSystemError.Operation, _ name: String) throws(FileSystemError) {
        guard ExportName.isPlain(name), !name.contains("\\"), !name.contains(":") else {
            throw FileSystemError(operation, name: name, code: EPERM)
        }
    }

    private static func failure(_ operation: FileSystemError.Operation, _ name: String, _ error: SMBError) -> FileSystemError {
        FileSystemError(operation, name: name, code: error.code)
    }

    private static func missing(_ error: SMBError) -> Bool {
        !error.disconnected && (error.status == SMBStatus.objectNameNotFound || error.status == SMBStatus.noSuchFile)
    }

    /// Free space as the server reports it. A server that won't say (some
    /// drop the connection when asked) counts as having room: a write that
    /// runs out of space then fails on its own (ENOSPC), keeping what's done.
    func availableBytes() throws -> Int64 {
        do throws(SMBError) {
            return try connection.freeBytes(folder)
        } catch {
            // Another server at the address isn't "room": said so.
            if error.isNotTheSameServer { throw Self.failure(.volume, ".", error) }
            return .max
        }
    }

    func begin(_ name: String, size: Int64) throws -> any ExportFileWriter {
        try check(.create, name)
        do throws(SMBError) {
            let temp = full(ExportName.temp(for: name, run: run))
            return SMBExportFileWriter(writer: try SMBPiecesWriter(creator: connection, pool: pieces, path: temp, size: size, plan: plan), name: name)
        } catch {
            throw Self.failure(.create, name, error)
        }
    }

    /// Whether something is under `name`, and if it's a folder.
    private func what(_ name: String) throws(FileSystemError) -> (there: Bool, folder: Bool) {
        do throws(SMBError) {
            // Opened, not looked up: some servers drop the connection when a
            // lookup of a missing name fails.
            return (try connection.exists(full(name)), false)
        } catch {
            if error.disconnected { throw Self.failure(.attributes, name, error) }
            // It couldn't be opened as a file: a folder?
            do throws(SMBError) {
                let entry = try connection.stat(full(name))
                return (true, entry.isDirectory)
            } catch {
                throw Self.failure(.attributes, name, error)
            }
        }
    }

    /// Without Replace, the server's own exclusive rename decides (a file
    /// or folder under the name: `.taken`). With Replace, a folder under
    /// the name is never replaced. A rename whose answer was lost may still
    /// have happened: then the file is there under its name, and the next
    /// export sees it.
    func commit(_ name: String, replacing: Bool) throws -> ExportCommit {
        try check(.rename, name)
        let temp = full(ExportName.temp(for: name, run: run))
        guard replacing else {
            do throws(SMBError) {
                try connection.rename(temp, to: full(name), replacing: false)
                return .created
            } catch {
                if error.code == EEXIST { return .taken }
                throw Self.failure(.rename, name, error)
            }
        }
        let found = try what(name)
        if found.folder { return .taken }
        do throws(SMBError) {
            try connection.rename(temp, to: full(name), replacing: true)
            return found.there ? .replaced : .created
        } catch {
            // A folder that appeared meanwhile is never replaced.
            if !error.disconnected, (try? what(name))?.folder == true { return .taken }
            throw Self.failure(.rename, name, error)
        }
    }

    func removeTemp(for name: String) throws {
        try check(.remove, name)
        let temp = full(ExportName.temp(for: name, run: run))
        func remove() throws(SMBError) {
            // Looked for first (a lookup of a missing name can drop the
            // connection on some servers).
            if try connection.exists(temp) { try connection.removeFile(temp) }
        }
        do throws(SMBError) {
            do throws(SMBError) {
                try remove()
            } catch {
                // The server can hold it a moment longer (a write that timed
                // out): once more. Not when the server is gone: that only
                // makes the failure, or Stop, take longer to show.
                if error.disconnected || Self.missing(error) { throw error }
                Thread.sleep(forTimeInterval: 0.5)
                try remove()
            }
        } catch {
            if Self.missing(error) { return }
            throw Self.failure(.remove, name, error)
        }
    }

    func removeSidecar(_ name: String) throws {
        try check(.remove, name)
        guard ExportName.isSidecar(name) else { throw FileSystemError(.remove, name: name, code: EPERM) }
        do throws(SMBError) {
            // Looked for first, as above; a folder is never removed.
            guard try connection.exists(full(name)) else { return }
            try connection.removeFile(full(name))
        } catch {
            if Self.missing(error) { return }
            throw Self.failure(.remove, name, error)
        }
    }

    /// Each file was flushed before it was closed, and the server commits
    /// each rename before it answers: nothing more to flush.
    func sync() throws {}
}

/// One file's temp file being written over SMB, in pieces.
final class SMBExportFileWriter: ExportFileWriter {
    private let writer: SMBPiecesWriter
    private let name: String

    init(writer: SMBPiecesWriter, name: String) {
        self.writer = writer
        self.name = name
    }

    func write(_ data: Data) throws {
        do throws(SMBError) { try writer.write(data) } catch {
            throw FileSystemError(.write, name: name, code: error.code)
        }
    }

    /// The original's modification time, so the next export sees the copy
    /// as the same file; flushed and closed.
    func finish(modificationTimeNanos: Int64) throws {
        let modified = modificationTimeNanos >= 0 ? Date(timeIntervalSince1970: Double(modificationTimeNanos) / 1e9) : nil
        do throws(SMBError) { try writer.finish(modified: modified) } catch {
            throw FileSystemError(.write, name: name, code: error.code)
        }
    }

    func close() { writer.close() }
}
