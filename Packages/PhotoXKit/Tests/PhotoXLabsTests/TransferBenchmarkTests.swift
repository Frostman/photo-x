import Darwin
import Foundation
import PhotoXFiles
import Testing
@testable import PhotoXLabs

/// The transfer benchmark on folders in the system temp directory: a
/// synthetic photo folder and an empty scratch folder.
struct TransferBenchmarkTests {
    /// A Files route under another name, so two routes can run side by side.
    final class Route: TransferRoute, @unchecked Sendable {
        let base: LocalTransferRoute
        let label: String, key: String
        /// Called after each folder the benchmark makes.
        var afterMakeFolder: (String) -> Void = { _ in }
        var photos: any FileSystem { base.photos }
        var photoFolder: URL { base.photoFolder }

        init(_ base: LocalTransferRoute, label: String, key: String) {
            self.base = base
            self.label = label
            self.key = key
        }

        func makeFolder(_ path: String) throws {
            try base.makeFolder(path)
            afterMakeFolder(path)
        }
        func names(inScratch path: String) throws -> [String] { try base.names(inScratch: path) }
        func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
            try base.export(data, as: name, in: folder, run: run)
        }
        func read(scratch path: String) throws -> Data { try base.read(scratch: path) }
        func removeFile(_ path: String) throws { try base.removeFile(path) }
        func removeFolder(_ path: String) throws { try base.removeFolder(path) }
    }

    private func folders() throws -> (photos: URL, scratch: URL, root: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "photox-transfer-\(UUID().uuidString)")
        let photos = root.appending(path: "shoot"), scratch = root.appending(path: "scratch")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        for i in 1 ... 40 {
            try Data(repeating: UInt8(i), count: 3000 + i).write(to: photos.appending(path: String(format: "DSC%05d.HIF", i)))
            if i <= 10 {
                try Data(repeating: UInt8(i), count: 9000 + i).write(to: photos.appending(path: String(format: "DSC%05d.ARW", i)))
            }
        }
        try Data("x".utf8).write(to: photos.appending(path: "notes.txt"))
        return (photos, scratch, root)
    }

    private var smallPlan: TransferPlan {
        var plan = TransferPlan()
        plan.rounds = 2
        plan.statCount = 3
        plan.headCount = 3
        plan.parallelCount = 4
        plan.parallel = 2
        plan.headBytes = 1024
        plan.wholeHIF = 1
        plan.wholeRAW = 1
        plan.exportHIF = 2
        plan.exportRAW = 1
        return plan
    }

    @Test func ownPathsAreOnlyInsideTheRoutesRunFolder() {
        #expect(TransferBenchmark.isOwnPath("photox-bench-abc12345-files", key: "files"))
        #expect(TransferBenchmark.isOwnPath("photox-bench-abc12345-files/round-1/a/b/bench-1.HIF", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc12345-direct/a", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-files", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-ABC12345-files", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc1234-files", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("DSC00001.ARW", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc12345-files/../DSC00001.ARW", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc12345-files//a", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc12345-files/./a", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("photox-bench-abc12345-files/a:b", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("../photox-bench-abc12345-files", key: "files"))
        #expect(!TransferBenchmark.isOwnPath("", key: "files"))
    }

    @Test func routesRefuseAnythingOutsideTheirRunFolder() throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let route = LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch)
        #expect(throws: FileSystemError.self) { try route.removeFile("../shoot/DSC00001.HIF") }
        #expect(throws: FileSystemError.self) { try route.removeFile("photox-bench-abc12345-direct/x") }
        let readOnly = LocalTransferRoute(photoFolder: f.photos, scratch: nil)
        #expect(throws: FileSystemError.self) { try readOnly.makeFolder("photox-bench-abc12345-files") }
        #expect(throws: FileSystemError.self) { try route.removeFolder("photox-bench-x/../../shoot") }
        #expect(throws: FileSystemError.self) { try route.makeFolder("elsewhere") }
        #expect(FileManager.default.fileExists(atPath: f.photos.appending(path: "DSC00001.HIF").path))
    }

    /// Two routes, two rounds, with export: numbers for both, every file
    /// read back the same, and nothing left in the scratch folder or the
    /// record. The photo folder is untouched.
    @Test func aRunMeasuresBothRoutesAndLeavesNothingBehind() async throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let before = try FileManager.default.contentsOfDirectory(atPath: f.photos.path).sorted()
        let a = Route(LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "a"), label: "A", key: "a")
        let b = Route(LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "b"), label: "B", key: "b")
        let store = TransferRecordStore(url: nil)
        let result = await TransferBenchmark.run([a, b], plan: smallPlan, export: true, warmRoute: b, store: store)

        #expect(result.error == nil)
        #expect(result.photoCount == 50)
        #expect(result.sameFolder == true)
        #expect(!result.reusedPhotos)
        for route in result.routes {
            #expect(route.errors.isEmpty, "\(route.errors)")
            #expect(route.listMs.count == 2)
            #expect(route.statMs.count == 6)
            #expect(route.headMs.count == 6)
            #expect(route.parallelBatchMs.count == 2)
            #expect(route.hifMBps.count == 2 && route.rawMBps.count == 2)
            #expect(route.exportWriteMs.count == 6 && route.exportRenameMs.count == 6 && route.exportSyncMs.count == 6)
            #expect(route.readBackMBps.count == 6)
            #expect(route.verified == true)
            #expect(route.foreign.isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
        #expect(store.load() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.photos.path).sorted() == before)
    }

    /// Too few photos for different ones each time: they're reused, and the
    /// result says so.
    @Test func fewPhotosAreReusedAndSaidSo() async throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        var plan = smallPlan
        plan.statCount = 30
        let a = Route(LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "a"), label: "A", key: "a")
        let result = await TransferBenchmark.run([a], plan: plan, export: false, warmRoute: nil, store: TransferRecordStore(url: nil))
        #expect(result.reusedPhotos)
        #expect(!result.exported)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
    }

    /// Something that isn't the benchmark's (here a file dropped into one
    /// of its folders) is never removed: its folder stays, it's reported,
    /// and the record keeps what's left. Once it's gone, cleaning up from
    /// the record removes the rest.
    @Test func foreignFilesAreLeftAndTheRecordCleansUpLater() async throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let route = Route(LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "a"), label: "A", key: "a")
        var dropped: URL?
        route.afterMakeFolder = { path in
            guard dropped == nil, path.hasSuffix("/a/b") else { return }
            let url = f.scratch.appending(path: path).appending(path: "._bench-1.HIF")
            try? Data("x".utf8).write(to: url)
            dropped = url
        }
        var plan = smallPlan
        plan.rounds = 1
        let store = TransferRecordStore(url: nil)
        let result = await TransferBenchmark.run([route], plan: plan, export: true, warmRoute: nil, store: store)
        #expect(result.routes[0].foreign == ["b/._bench-1.HIF"])
        #expect(result.routes[0].verified == true)
        let record = try #require(store.load())
        let left = try #require(record.made["a"])
        #expect(left.allSatisfy { !TransferBenchmark.isFile($0) })
        #expect(left.first?.hasPrefix("photox-bench-") == true)
        let dropURL = try #require(dropped)
        #expect(FileManager.default.fileExists(atPath: dropURL.path))

        try FileManager.default.removeItem(at: dropURL)
        let cleaned = TransferBenchmark.cleanUp(record, route: route, store: store)
        #expect(cleaned.errors.isEmpty && cleaned.foreign.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
        #expect(store.load() == nil)
    }

    /// An earlier run's record has to be dealt with before another export:
    /// nothing is written, and the record stays.
    @Test func anUnfinishedRecordBlocksTheNextExport() async throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = TransferRecordStore(url: nil)
        var old = TransferRecord(run: "abc12345", started: Date())
        old.made["a"] = ["photox-bench-abc12345-a"]
        try store.save(old)
        let a = Route(LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "a"), label: "A", key: "a")
        let result = await TransferBenchmark.run([a], plan: smallPlan, export: true, warmRoute: nil, store: store)
        #expect(result.error != nil)
        #expect(store.load() == old)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.scratch.path).isEmpty)
    }

    /// Cleaning up in a folder without that run's folder (the wrong one)
    /// touches nothing and keeps the record.
    @Test func cleanUpElsewhereKeepsTheRecord() throws {
        let f = try folders()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = TransferRecordStore(url: nil)
        var record = TransferRecord(run: "abc12345", started: Date())
        record.made["a"] = ["photox-bench-abc12345-a", "photox-bench-abc12345-a/round-1"]
        try store.save(record)
        let a = LocalTransferRoute(photoFolder: f.photos, scratch: f.scratch, key: "a")
        let out = TransferBenchmark.cleanUp(record, route: a, store: store)
        #expect(!out.errors.isEmpty)
        #expect(store.load() == record)
    }

    /// A record saved to a file survives (a crash) and comes back.
    @Test func theRecordIsSavedToAFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-transfer-\(UUID().uuidString)/record.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var record = TransferRecord(run: "abc12345", started: Date(timeIntervalSince1970: 1))
        record.made["direct"] = ["photox-bench-abc12345-direct", "photox-bench-abc12345-direct/round-1"]
        try TransferRecordStore(url: url).save(record)
        #expect(TransferRecordStore(url: url).load() == record)
        TransferRecordStore(url: url).clear()
        #expect(TransferRecordStore(url: url).load() == nil)
    }
}

struct TransferReportTests {
    @Test func theReportShowsBothRoutesAndNoNames() {
        var files = TransferRouteResult(label: "Files")
        files.listMs = [800, 820, 790]
        files.hifMBps = [30, 32]
        files.exportMBps = [20]
        files.exportSyncMs = [12]
        files.verified = true
        var direct = TransferRouteResult(label: "Direct SMB")
        direct.listMs = [240, 250]
        direct.hifMBps = [60]
        direct.exportMBps = [55]
        direct.verified = true
        direct.errors = ["read: read Operation timed out"]
        var result = TransferResult(date: Date(timeIntervalSince1970: 0), plan: TransferPlan(), routes: [files, direct])
        result.photoCount = 4812
        result.sameFolder = true
        result.exported = true
        result.notes = ["Dialect": "3.1.1"]
        let text = TransferReport.text(result)
        #expect(text.contains("same folder both ways"))
        #expect(text.contains("Files") && text.contains("Direct SMB"))
        #expect(text.contains("800 (790–820)"))
        #expect(text.contains("folder flush (ms)"))
        #expect(text.contains("n/a"))
        #expect(text.contains("Dialect: 3.1.1"))
        #expect(text.contains("Direct SMB: read: read Operation timed out"))
        #expect(!text.contains("DSC"))
    }
}
