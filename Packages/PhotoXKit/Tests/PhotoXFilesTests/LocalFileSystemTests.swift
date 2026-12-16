import Foundation
import Testing
@testable import PhotoXFiles
import PhotoXModel

/// Runs against a fresh temp folder (never `sample/`, never a card).
struct LocalFileSystemTests {
    let fs = LocalFileSystem()

    private func makeFolder(_ files: [String: Data]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoXFilesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: dir.appendingPathComponent(name)) }
        return dir
    }

    @Test func listsNamesUnfiltered() throws {
        let dir = try makeFolder(["DSC00001.ARW": Data([1]), "DSC00001.HIF": Data([2]), "._DSC00001.HIF": Data(), ".hidden": Data()])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Set(try fs.names(in: dir)) == ["DSC00001.ARW", "DSC00001.HIF", "._DSC00001.HIF", ".hidden"])
    }

    @Test func listingAMissingFolderThrowsENOENT() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString)")
        #expect(throws: FileSystemError(.list, name: missing.lastPathComponent, code: ENOENT)) {
            try fs.names(in: missing)
        }
    }

    @Test func fingerprintHasSizeAndNanosecondTime() throws {
        let dir = try makeFolder(["a.HIF": Data(count: 1234)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.HIF")
        let when = Date(timeIntervalSince1970: 1_764_000_000.25)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: file.path)
        let fp = try fs.fingerprint(of: file)
        #expect(fp.name == "a.HIF")
        #expect(fp.size == 1234)
        #expect(abs(fp.modificationTimeNanos - 1_764_000_000_250_000_000) < 1_000_000)
    }

    /// The write side's look at the photo's own file: the same size and
    /// time as indexing's lookup, nil when gone, nothing outside the folder.
    @Test func anOpenFolderLooksUpAFileAsIndexingDoes() throws {
        let dir = try makeFolder(["DSC00001.ARW": Data(count: 321)])
        defer { try? FileManager.default.removeItem(at: dir) }
        let volume = try #require(try fs.volumeIdentity(of: dir))
        let indexed = try fs.fingerprint(of: dir.appendingPathComponent("DSC00001.ARW"))
        try fs.withFolder(dir, on: volume) { (folder: any SidecarFolder) throws -> Void in
            #expect(try folder.fingerprint(of: "DSC00001.ARW") == indexed)
            #expect(try folder.fingerprint(of: "DSC00002.ARW") == nil)
            #expect(throws: FileSystemError.self) { try folder.fingerprint(of: "../DSC00001.ARW") }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["DSC00001.ARW"], "nothing added")
    }

    @Test func readsRangesAndStopsAtEndOfFile() throws {
        let bytes = Data((0 ..< 1000).map { UInt8($0 % 251) })
        let dir = try makeFolder(["a.HIF": bytes])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.HIF")
        #expect(try fs.read(file, offset: 0, length: 10) == bytes.prefix(10))
        #expect(try fs.read(file, offset: 990, length: 100) == bytes.suffix(10))
        #expect(try fs.read(file, offset: 2000, length: 10).isEmpty)
        #expect(try fs.read(file, offset: 0, length: 0).isEmpty)
    }

    @Test func hugeLengthReadsToEndWithoutOverAllocating() throws {
        let bytes = Data((0 ..< 300).map { UInt8($0 % 251) })
        let dir = try makeFolder(["a.HIF": bytes])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.HIF")
        #expect(try fs.read(file, offset: 100, length: Int.max) == bytes.dropFirst(100))
        #expect(try LocalFileSystem(uncachedReads: true).read(file, offset: 0, length: 300) == bytes)
    }

    @Test func listsNonASCIINamesAndManyEntries() throws {
        var files: [String: Data] = ["Café ü 写真.HIF": Data([1])]
        for i in 0 ..< 500 { files[String(format: "DSC%05d.ARW", i)] = Data() }
        let dir = try makeFolder(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = try fs.names(in: dir)
        #expect(names.count == 501)
        #expect(names.contains { $0.precomposedStringWithCanonicalMapping == "Café ü 写真.HIF" })
    }

    @Test func readingAMissingFileThrowsOpenError() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).HIF")
        #expect(throws: FileSystemError(.open, name: missing.lastPathComponent, code: ENOENT)) {
            try fs.read(missing, offset: 0, length: 1)
        }
    }
}

struct ExportFolderTests {
    /// Free space from a volume's counts never traps, whatever it reports.
    @Test func freeSpaceIsCapped() {
        #expect(LocalExportFolder.bytes(blocks: 10, of: 4096) == 40_960)
        #expect(LocalExportFolder.bytes(blocks: .max, of: 4096) == .max)
        #expect(LocalExportFolder.bytes(blocks: UInt64(Int64.max) / 2, of: 4) == .max)
        #expect(LocalExportFolder.bytes(blocks: 0, of: .max) == 0)
    }
}
