import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXExport

/// The look at the target after an export. It only reads.
struct ExportCheckTests {
    let fs = LocalFileSystem()
    let clash = NameClashTests()

    /// Two photos exported, the second's HIF and sidecar there before.
    func exported(_ s: Scratch, digits: String? = "120") throws -> Exporter.Outcome {
        let time = NameClashTests.time(second: 2, digits: digits)
        let files = [try clash.photo(s, "DSC00001.HIF", time, bytes: 100), try clash.photo(s, "DSC00001.ARW", time), try s.file("DSC00001.xmp", bytes: 30),
                     try clash.photo(s, "DSC00002.HIF", time, bytes: 100), try clash.photo(s, "DSC00002.ARW", time), try s.file("DSC00002.xmp", bytes: 30)]
        for name in ["DSC00002.HIF", "DSC00002.xmp"] {
            try FileManager.default.copyItem(at: s.source.appending(path: name), to: s.target.appending(path: name))
        }
        let (_, outcome) = try clash.export(s, plan(files, captureTimes: ["dsc00001": time, "dsc00002": time]))
        #expect(outcome.failure == nil && outcome.copied == 4 && outcome.identical == 2)
        #expect(Set(outcome.expected.map(\.fingerprint.name)) == Set(files.map(\.name)) && outcome.expected.filter(\.copied).count == 4)
        return outcome
    }

    func report(_ outcome: Exporter.Outcome, _ s: Scratch, using fs: any FileSystem = LocalFileSystem()) async -> ExportCheck.Report? {
        guard case .done(let report) = await ExportCheck.run(outcome.expected, in: s.target, using: fs) else { return nil }
        return report
    }

    @Test func everythingThereIsCheckedAndNothingWritten() async throws {
        let s = try Scratch()
        let outcome = try exported(s)
        try s.file("notes.txt", bytes: 5, in: s.target)
        let before = clash.contents(s), dates = try s.names().map { try fs.fingerprint(of: s.target.appending(path: $0)) }
        let counting = Probe(), seen = Seen()
        guard case .done(let report) = await ExportCheck.run(outcome.expected, in: s.target, using: counting, progress: { seen.add($0) }) else {
            Issue.record("not done"); return
        }
        #expect(report.checked == 6 && report.problems.isEmpty && report.otherDate.isEmpty)
        #expect(counting.lookups == 6 && counting.reads >= 4, "every image's capture time is read")
        #expect(seen.all.sorted() == Array(1 ... 6))
        let after = try s.names().map { try fs.fingerprint(of: s.target.appending(path: $0)) }
        #expect(clash.contents(s) == before && dates == after)
    }

    @Test func eachProblemIsNamed() async throws {
        let s = try Scratch()
        let outcome = try exported(s)
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.xmp"))
        try clash.photo(s, "DSC00001.ARW", NameClashTests.time(second: 2), bytes: 150, in: s.target)
        try clash.photo(s, "DSC00001.HIF", NameClashTests.time(second: 1), bytes: 100, in: s.target)   // another photo, same size and date
        try clash.photo(s, "DSC00002.ARW", nil, in: s.target)                                          // its header is gone
        try s.file("DSC00002.xmp", bytes: 30, in: s.target, secondsAgo: 60, seed: 8)                   // was there; changed since
        let report = try #require(await report(outcome, s))
        #expect(report.checked == 6 && report.missing == ["DSC00001.xmp"] && report.wrongSize == ["DSC00001.ARW"])
        #expect(report.wrongImage == ["DSC00001.HIF", "DSC00002.ARW"] && report.changed == ["DSC00002.xmp"] && report.otherDate.isEmpty)
    }

    /// A share that doesn't keep dates: an image's capture time stands in
    /// for its date; a sidecar's date is only noted.
    @Test func datesThatArentKeptAreANoteNotAProblem() async throws {
        for (digits, noted) in [("120", ["DSC00001.xmp"]), (nil, ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"])] as [(String?, [String])] {
            let s = try Scratch()
            let outcome = try exported(s, digits: digits)
            for name in ["DSC00001.HIF", "DSC00001.ARW", "DSC00001.xmp"] {
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: s.target.appending(path: name).path)
            }
            let report = try #require(await report(outcome, s))
            #expect(report.problems.isEmpty && report.otherDate == noted)
        }
    }

    /// A sidecar saved again between the page and the copy is compared with
    /// what was written, not with what was planned.
    @Test func aSidecarSavedAgainIsCheckedAsWritten() async throws {
        let s = try Scratch()
        let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00001.xmp", bytes: 30)]
        let planned = plan(files), found = try check(planned, s.target)
        try s.file("DSC00001.xmp", bytes: 45, secondsAgo: 10, seed: 3)
        let outcome = Exporter.run(planned, from: s.source, to: s.target, check: found, confirmed: [], choice: .skip, read: fs, write: fs)
        let report = try #require(await report(outcome, s))
        #expect(report.checked == 2 && report.problems.isEmpty && report.otherDate.isEmpty)
    }

    /// What the user left isn't expected; what they replaced is, under the
    /// name it has there.
    @Test func onlyWhatWasExportedIsExpected() async throws {
        for choice in ConflictChoice.allCases {
            let s = try Scratch()
            let files = [try s.file("DSC00001.HIF", bytes: 100), try s.file("DSC00001.xmp", bytes: 30), try s.file("DSC00002.HIF", bytes: 100)]
            try FileManager.default.copyItem(at: s.source.appending(path: "DSC00001.HIF"), to: s.target.appending(path: "DSC00001.HIF"))
            try s.file("dsc00001.XMP", bytes: 20, in: s.target, seed: 9)
            try s.file("DSC00002.HIF", bytes: 60, in: s.target, seed: 9)   // another photo
            let (_, outcome) = try clash.export(s, plan(files), choice)
            let expected = [ConflictChoice.skip: ["DSC00001.HIF"], .replaceChanged: ["DSC00001.HIF", "dsc00001.XMP"],
                            .replaceAll: ["DSC00001.HIF", "DSC00002.HIF", "dsc00001.XMP"]][choice]
            #expect(outcome.expected.map(\.fingerprint.name).sorted() == expected)
            let report = try #require(await report(outcome, s))
            #expect(report.checked == expected?.count && report.problems.isEmpty)
        }
    }

    /// The drive or share is gone, or gives errors: that's not "missing".
    @Test func aTargetThatCantBeReadCouldntBeChecked() async throws {
        let s = try Scratch()
        let outcome = try exported(s)
        for probe in [Probe(failing: "DSC00001.ARW"), Probe(failingReads: "DSC00001.ARW"), Probe(listings: 0)] {
            guard case .couldNot(let why) = await ExportCheck.run(outcome.expected, in: s.target, using: probe) else { Issue.record("checked"); continue }
            #expect(!why.isEmpty)
        }
        // Pulled halfway: the files are all missing, but so is the folder.
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.ARW"))
        guard case .couldNot = await ExportCheck.run(outcome.expected, in: s.target, using: Probe(listings: 1)) else { Issue.record("checked"); return }
    }

    /// A name that isn't listed is never asked of a server of our own: some
    /// drop the connection then. One the first listing missed is looked at
    /// after all, and in a folder of the Files app also one no listing had.
    @Test func missingFilesAreToldFromTheListing() async throws {
        let s = try Scratch()
        let outcome = try exported(s)
        for always in [false, true] {
            let all = try #require(await report(outcome, s, using: Probe(hiding: "DSC00001.ARW", always: always)))
            #expect(all.checked == 6 && all.problems.isEmpty)
        }
        try FileManager.default.removeItem(at: s.target.appending(path: "DSC00001.ARW"))
        let gone = try #require(await report(outcome, s))
        #expect(gone.checked == 6 && gone.missing == ["DSC00001.ARW"])
        // The same folder as a server's: the name is never looked up.
        let server = AsServer(folder: s.target)
        guard case .done(let there) = await ExportCheck.run(outcome.expected, in: AsServer.url, using: server) else { Issue.record("not done"); return }
        #expect(there == gone && !server.asked.contains("DSC00001.ARW") && server.asked.count == 5)
    }

    /// Locked by another app, or not ours to read: there, but not checked.
    /// Neither fine nor the wrong image.
    @Test func aLockedFileIsNeitherFineNorWrong() async throws {
        let s = try Scratch()
        let outcome = try exported(s)
        for code in [EACCES, EPERM, ETXTBSY] {
            for probe in [Probe(failing: "DSC00001.HIF", code: code), Probe(failingReads: "DSC00001.HIF", code: code)] {
                let report = try #require(await report(outcome, s, using: probe))
                #expect(report.unreadable == ["DSC00001.HIF"] && report.problems.isEmpty && report.checked == 6)
            }
        }
    }

    @Test func stopEndsItWithoutAnAnswer() async throws {
        let s = try Scratch()
        let outcome = try exported(s), seen = Seen()
        let result = await ExportCheck.run(outcome.expected, in: s.target, using: fs, lanes: 1, progress: { seen.add($0) }, shouldStop: { seen.all.count >= 2 })
        #expect(result == .stopped && seen.all == [1, 2])
        #expect(await ExportCheck.run([], in: s.target, using: fs) == .done(.init()), "nothing to check")
    }
}

/// Numbers told from any thread.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var numbers: [Int] = []
    var all: [Int] { lock.withLock { numbers } }
    func add(_ n: Int) { lock.withLock { numbers.append(n) } }
}

/// A real folder under a URL that isn't a file's, as a saved server's.
final class AsServer: FileSystem, @unchecked Sendable {
    static let url = URL(string: "photox-smb://server/share/Picks/")!
    let base = LocalFileSystem()
    let folder: URL
    private let lock = NSLock()
    private var names: Set<String> = []
    var asked: Set<String> { lock.withLock { names } }
    init(folder: URL) { self.folder = folder }
    private func local(_ file: URL) -> URL { folder.appending(path: file.lastPathComponent, directoryHint: .notDirectory) }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: self.folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        _ = lock.withLock { names.insert(file.lastPathComponent) }
        return try base.fingerprint(of: local(file))
    }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(local(file), offset: offset, length: length) }
}
