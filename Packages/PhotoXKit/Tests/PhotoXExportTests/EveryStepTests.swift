import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXExport

/// An export of several photos, over and over, with one step more failing
/// each time (or the Stop there), until none does. Whatever step it is:
/// nothing damaged under a photo's name, no photo with another's sidecar, no
/// sidecar without its photo, nothing touched the user didn't confirm; and
/// the next export finishes the job.
@Suite(.timeLimit(.minutes(2)))
struct EveryStepTests {
    let fs = LocalFileSystem()
    let clash = NameClashTests()

    /// 1 new; 2 the same photo with an older rating there; 3 another photo's
    /// name there, with its sidecar; 4 there already; 5 unrated, over a
    /// cut-off copy with an old sidecar.
    func shoot(_ s: Scratch) throws -> ExportPlan {
        let time = NameClashTests.time(second: 2), other = NameClashTests.time(second: 40)
        var files: [PhotoFile] = [], times: [String: CaptureTime] = [:]
        for i in 1 ... 5 {
            let stem = "DSC0000\(i)"
            files.append(try clash.photo(s, stem + ".HIF", time, bytes: 900 + i))
            files.append(try clash.photo(s, stem + ".ARW", time, bytes: 2000 + i))
            if i != 5 { files.append(try s.file(stem + ".xmp", bytes: 40 + i)) }
            times[stem.lowercased()] = time
        }
        for name in ["DSC00002.HIF", "DSC00002.ARW", "DSC00004.HIF", "DSC00004.ARW", "DSC00004.xmp"] {
            try FileManager.default.copyItem(at: s.source.appending(path: name), to: s.target.appending(path: name))
        }
        try s.file("DSC00002.xmp", bytes: 30, in: s.target, seed: 9)
        for name in ["DSC00003.HIF", "DSC00003.ARW"] { try clash.photo(s, name, other, bytes: 700, in: s.target, seed: 9) }
        try s.file("DSC00003.xmp", bytes: 31, in: s.target, seed: 9)
        try clash.photo(s, "DSC00005.ARW", time, bytes: 1500, in: s.target, seed: 9)
        try s.file("DSC00005.xmp", bytes: 32, in: s.target, seed: 9)
        try s.file("notes.txt", bytes: 5, in: s.target)
        return plan(files, captureTimes: times)
    }

    /// What must hold after any end of the export.
    func check(_ s: Scratch, _ before: [String: Data], _ why: String) {
        let now = clash.contents(s)
        for (name, data) in now {
            let ours = s.contents(name, in: s.source)
            #expect(data == ours || data == before[name], "\(why): \(name) is neither ours nor what was there")
        }
        #expect(now["notes.txt"] == before["notes.txt"] && !now.keys.contains { $0.hasSuffix(".photox-part") }, "\(why)")
        for i in 1 ... 5 {
            let stem = "DSC0000\(i)", xmp = now[stem + ".xmp"]
            let images = [".HIF", ".ARW"].compactMap { now[stem + $0] }
            let oursThere = [".HIF", ".ARW"].filter { ext in now[stem + ext].map { $0 == s.contents(stem + ext, in: s.source) } ?? false }
            guard let xmp else { continue }
            if xmp == s.contents(stem + ".xmp", in: s.source) {
                #expect(oursThere.count == images.count && !images.isEmpty, "\(why): \(stem) has our sidecar, so only our images")
            } else {
                #expect(i == 2 || images.allSatisfy { data in [".HIF", ".ARW"].contains { before[stem + $0] == data } },
                        "\(why): \(stem) has its old sidecar, so none of our images")
            }
        }
    }

    @Test(arguments: [false, true]) func anyStepCanFailOrBeStopped(stops: Bool) throws {
        var step = 0, ends = 0
        while step < 200 {
            let s = try Scratch(), exported = try shoot(s), before = clash.contents(s)
            let sources = Dictionary(uniqueKeysWithValues: s.names(in: s.source).map { ($0, s.contents($0, in: s.source)) })
            let found = try PhotoXExportTests.check(exported, s.target)
            #expect(found.conflicts.map(\.stem) == ["DSC00002", "DSC00003", "DSC00005"])
            let steps = Steps(failing: stops ? nil : step)
            let outcome = Exporter.run(exported, from: s.source, to: s.target, check: found, confirmed: found.conflicts, choice: .replaceAll,
                                       read: fs, write: steps, chunk: 512, shouldStop: { stops && steps.count > step })
            check(s, before, "\(stops ? "stop" : "failure") at step \(step)")
            #expect(s.names(in: s.source).allSatisfy { s.contents($0, in: s.source) == sources[$0] }, "the shoot is only read")
            let ended = outcome.failure != nil || outcome.stopped
            if ended { ends += 1 }

            // Again, nothing failing: it completes, asking about what's left.
            let again = try PhotoXExportTests.check(exported, s.target)
            let second = Exporter.run(exported, from: s.source, to: s.target, check: again, confirmed: again.conflicts, choice: .replaceAll, read: fs, write: fs)
            #expect(second.failure == nil && second.unconfirmed.isEmpty && second.unfinished.isEmpty, "\(second.failure ?? "")")
            let done = clash.contents(s)
            #expect(done.count == 15 && exported.files.allSatisfy { done[$0.name] == s.contents($0.name, in: s.source) }, "after step \(step)")
            if !ended { break }
            step += 1
        }
        #expect(step < 200 && ends > (stops ? 15 : 40), "\(ends) steps failed in turn, then none")
    }
}

/// The real file system whose `failing`th step on the target (making,
/// writing, finishing, renaming, removing, flushing) fails.
final class Steps: ExportFileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    let failing: Int?
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    init(failing: Int?) { self.failing = failing }

    func step(_ operation: FileSystemError.Operation, _ name: String) throws(FileSystemError) {
        let mine = lock.withLock { defer { n += 1 }; return n }
        if mine == failing { throw FileSystemError(operation, name: name, code: [EIO, ENOSPC, ENOTCONN][mine % 3]) }
    }

    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
    func isSameFolder(_ target: URL, as source: URL) -> Bool { base.isSameFolder(target, as: source) }
    func isFolder(_ target: URL, in source: URL) -> Bool { base.isFolder(target, in: source) }
    func withExportFolder<T>(_ target: URL, from source: URL, _ body: (any ExportFolder) throws -> T) throws -> T {
        try base.withExportFolder(target, from: source) { try body(Folder(inner: $0, steps: self)) }
    }

    final class Folder: ExportFolder {
        let inner: any ExportFolder
        let steps: Steps
        init(inner: any ExportFolder, steps: Steps) { self.inner = inner; self.steps = steps }
        func availableBytes() throws -> Int64 { try inner.availableBytes() }
        func begin(_ name: String, size: Int64) throws -> any ExportFileWriter {
            try steps.step(.create, name)
            return Writer(inner: try inner.begin(name, size: size), name: name, steps: steps)
        }
        func commit(_ name: String, replacing: Bool) throws -> ExportCommit {
            try steps.step(.rename, name)
            return try inner.commit(name, replacing: replacing)
        }
        // Cleaning up works: a temp file that stays is seen as an unfinished copy.
        func removeTemp(for name: String) throws { try inner.removeTemp(for: name) }
        func removeSidecar(_ name: String) throws {
            try steps.step(.remove, name)
            try inner.removeSidecar(name)
        }
        func sync() throws {
            try steps.step(.sync, ".")
            try inner.sync()
        }
    }

    final class Writer: ExportFileWriter {
        let inner: any ExportFileWriter
        let name: String
        let steps: Steps
        init(inner: any ExportFileWriter, name: String, steps: Steps) { self.inner = inner; self.name = name; self.steps = steps }
        func write(_ data: Data) throws {
            try steps.step(.write, name)
            try inner.write(data)
        }
        func finish(modificationTimeNanos: Int64) throws {
            try steps.step(.sync, name)
            try inner.finish(modificationTimeNanos: modificationTimeNanos)
        }
        func close() { inner.close() }
    }
}
