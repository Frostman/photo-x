import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXLabs

/// A route whose copies refuse names starting with "_" (their temp file
/// starts with "._", which a vetoing NAS refuses).
private final class VetoingRoute: TransferRoute, @unchecked Sendable {
    let inner: LocalTransferRoute
    init(_ inner: LocalTransferRoute) { self.inner = inner }
    var label: String { inner.label }
    var key: String { inner.key }
    var photos: any FileSystem { inner.photos }
    var photoFolder: URL { inner.photoFolder }
    func makeFolder(_ path: String) throws { try inner.makeFolder(path) }
    func names(inScratch path: String) throws -> [String] { try inner.names(inScratch: path) }
    func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
        if name.hasPrefix("_") { throw FileSystemError(.create, name: "." + name, code: ENOENT) }
        return try inner.export(data, as: name, in: folder, run: run)
    }
    func read(scratch path: String) throws -> Data { try inner.read(scratch: path) }
    func removeFile(_ path: String) throws { try inner.removeFile(path) }
    func removeFolder(_ path: String) throws { try inner.removeFolder(path) }
}

/// The app's local sidecar writing, refusing any name starting with "._"
/// as if it weren't there (Samba's `veto files`), the way a NAS does.
private final class VetoingFileSystem: SidecarFileSystem, @unchecked Sendable {
    let local = LocalFileSystem()
    func names(in folder: URL) throws(FileSystemError) -> [String] { try local.names(in: folder) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try local.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try local.read(file, offset: offset, length: length)
    }
    func volumeIdentity(of folder: URL) throws(FileSystemError) -> VolumeIdentity? { try local.volumeIdentity(of: folder) }
    func withFolder<T>(_ folder: URL, on volume: VolumeIdentity, _ body: (any SidecarFolder) throws -> T) throws -> T {
        try local.withFolder(folder, on: volume) { try body(Vetoing(inner: $0)) }
    }

    final class Vetoing: SidecarFolder {
        let inner: any SidecarFolder
        init(inner: any SidecarFolder) { self.inner = inner }
        private func vetoed(_ name: String) -> Bool { name.hasPrefix("._") }
        func read(_ name: String) throws -> Data? { vetoed(name) ? nil : try inner.read(name) }
        func exists(_ name: String) throws -> Bool { vetoed(name) ? false : try inner.exists(name) }
        func createNew(_ name: String, contents: Data) throws -> SyncLevel {
            if vetoed(name) { throw FileSystemError(.create, name: name, code: ENOENT) }
            return try inner.createNew(name, contents: contents)
        }
        func rename(_ from: String, to: String, replacing: Bool) throws { try inner.rename(from, to: to, replacing: replacing) }
        func remove(_ name: String) throws { try inner.remove(name) }
        func sync() throws -> SyncLevel { try inner.sync() }
        func fingerprint(of name: String) throws -> FileFingerprint? { try inner.fingerprint(of: name) }
    }
}

/// The sidecar save test on an empty scratch folder in the system temp
/// directory, through the app's own local sidecar writing: every save
/// lands, both checks pass, and nothing is left.
struct SidecarSaveTestTests {
    private final class Host: SidecarQueueHost {
        func beginAccess(to folder: URL) {}
        func endAccess(to folder: URL) {}
        func beginBackgroundWork() {}
        func endBackgroundWork() {}
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-saves-\(UUID().uuidString)/scratch")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func way(_ scratch: URL, label: String = "Files", key: String = "files") -> SidecarSaveTest.Way {
        SidecarSaveTest.Way(label: label, route: LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: label, key: key),
                            fs: LocalFileSystem(), url: { scratch.appending(path: $0) }, host: Host())
    }

    @Test func everySaveLandsBothChecksPassAndNothingIsLeft() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch), way(scratch, label: "Other", key: "other")], photos: 3, rounds: 2,
                                               store: store, cancelled: { false })
        for row in result.rows {
            #expect(row.asked == 6 && row.saved == 6 && row.settleMs.count == 6 && row.wrongOnDisk == 0, "\(row)")
            #expect(row.leftoverHandled == true && row.conflictHandled == true, "\(row.errors)")
            #expect(row.underscore == "saved")
        }
        #expect(result.passed)
        #expect(result.leftBehind.isEmpty && result.foreign.isEmpty && result.errors.isEmpty, "\(result)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(store.load() == nil)
        let text = SidecarSaveTest.text(result, header: [("Device", "iPhone19,4")])
        #expect(text.contains("every save landed") && text.contains("Other"))
        #expect(text.contains("a name starting with _ (_bench-u): saved"))
        // The comparison explains its own columns, not keep saving's.
        #expect(text.contains("Interrupted:") && !text.contains("Cut short,"))
    }

    /// A server that refuses names starting with "._" (Samba's default
    /// `fruit` veto): the "_" photo's save is reported as not saved; the
    /// rest of the run passes and nothing is left.
    @Test func aRefusedUnderscoreNameIsReportedOnItsOwn() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        let vetoing = SidecarSaveTest.Way(label: "Files", route: LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: "Files", key: "files"),
                                          fs: VetoingFileSystem(), url: { scratch.appending(path: $0) }, host: Host())
        let result = await SidecarSaveTest.run([vetoing], photos: 2, rounds: 1, store: store, cancelled: { false })
        let row = try #require(result.rows.first)
        #expect(row.underscore?.hasPrefix("NO:") == true, "\(row)")
        #expect(row.saved == row.asked && row.wrongOnDisk == 0)
        #expect(result.passed && result.leftBehind.isEmpty, "\(result)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    @Test func keepSavingSavesUntilTheTimeIsUp() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch)], photos: 2, minutes: 0.1, store: store, cancelled: { false })
        let row = try #require(result.rows.first)
        // Past the first cycle (2 photos): the 3rd save on is still a change.
        #expect(row.asked >= 3 && row.saved == row.asked && row.wrongOnDisk == 0 && row.unsettled == 0, "\(row)")
        #expect(row.leftoverHandled == nil && row.settleMs.count == row.asked)
        #expect(result.passed && result.leftBehind.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        let text = SidecarSaveTest.text(result, header: [])
        #expect(text.contains("Cut short,") && !text.contains("Interrupted:"))
    }

    @Test func anUnfinishedEarlierRunIsNeverWrittenOver() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        var earlier = TransferRecord(run: "abcd1234", started: Date())
        earlier.made["files"] = ["photox-bench-abcd1234-files"]
        try store.save(earlier)
        let result = await SidecarSaveTest.run([way(scratch)], store: store, cancelled: { false })
        #expect(result.refused != nil && !result.passed)
        #expect(store.load() == earlier)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    /// Every save is a change: each photo's next change differs from its
    /// last, so keep saving keeps writing (5 photos, the app's default).
    @Test func everySaveChangesTheSidecar() {
        for p in 0 ..< 5 {
            for c in 0 ..< 20 {
                let before = SidecarSaveTest.intent(cycle: c, photo: p).applied(to: .empty)
                let after = SidecarSaveTest.intent(cycle: c + 1, photo: p).applied(to: before)
                #expect(after != before, "photo \(p), cycle \(c)")
            }
        }
        #expect(SidecarSaveTest.otherRating(than: "2") != "2" && SidecarSaveTest.otherRating(than: nil) == "2")
    }

    /// A way that couldn't make its folder didn't run: never a pass.
    @Test func aWayThatDidntRunIsNotAPass() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let missing = scratch.appending(path: "not-there")
        let broken = SidecarSaveTest.Way(label: "Broken", route: LocalTransferRoute(photoFolder: missing, scratch: missing, label: "Broken", key: "broken"),
                                         fs: LocalFileSystem(), url: { missing.appending(path: $0) }, host: Host())
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch), broken], photos: 2, rounds: 1, store: store, cancelled: { false })
        #expect(result.rows[0].setUp && !result.rows[1].setUp && result.rows[1].asked == 0)
        #expect(!result.passed)
        #expect(SidecarSaveTest.text(result, header: []).contains("didn't run"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty && store.load() == nil)
    }

    /// The clean-up treats the test's own sidecar temp files as files.
    @Test func sidecarTempFilesAreFiles() {
        #expect(TransferBenchmark.isFile("photox-bench-abcd1234-direct/.bench-1.xmp.photox-next"))
        #expect(TransferBenchmark.isFile("photox-bench-abcd1234-direct/bench-1.xmp"))
        #expect(!TransferBenchmark.isFile("photox-bench-abcd1234-direct/.other.xmp.photox-next"))
        #expect(!TransferBenchmark.isFile("photox-bench-abcd1234-direct/w1"))
        // The photo whose name starts with "_", its sidecar and temp.
        for name in ["_bench-u.HIF", "_bench-u.xmp", "._bench-u.xmp.photox-next"] {
            #expect(TransferBenchmark.isFile("photox-bench-abcd1234-direct/" + name), "\(name)")
        }
        for name in ["__bench-1.xmp", "_other.xmp", "._bench-u", "._other.xmp.photox-next"] {
            #expect(!TransferBenchmark.isFile("photox-bench-abcd1234-direct/" + name), "\(name)")
        }
    }

    /// A server that refuses "._" names refuses the "_" photo's own copy
    /// first (its export temp starts with "._" too): said so, and the
    /// rest of the run is untouched.
    @Test func aRefusedUnderscorePhotoCopyIsReported() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let route = VetoingRoute(LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: "Files", key: "files"))
        let way = SidecarSaveTest.Way(label: "Files", route: route, fs: LocalFileSystem(), url: { scratch.appending(path: $0) }, host: Host())
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way], photos: 2, rounds: 1, store: store, cancelled: { false })
        let row = try #require(result.rows.first)
        #expect(row.underscore?.hasPrefix("NO: its photo couldn't be copied in") == true, "\(row)")
        #expect(result.passed && result.leftBehind.isEmpty, "\(result)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    /// A run cut short leaves the "_" photo's names in the record; the
    /// clean-up of unfinished runs removes them, its sidecar temp only if
    /// it's there.
    @Test func anUnfinishedUnderscoreCheckIsCleanedUp() throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let route = LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: "Files", key: "files")
        let top = "photox-bench-abcd1234-files"
        try route.makeFolder(top)
        try Data("photo".utf8).write(to: scratch.appending(path: "\(top)/_bench-u.HIF"))
        var made = [top, "\(top)/_bench-u.HIF", "\(top)/_bench-u.xmp", "\(top)/._bench-u.xmp.photox-next"]
        var out = TransferRouteResult(label: "Files")
        TransferBenchmark.cleanRound(route, made: &made, keep: top, run: "abcd1234", clock: { 0 }, into: &out)
        #expect(made == [top] && out.errors.isEmpty, "\(made) \(out.errors)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.appending(path: top).path).isEmpty)
    }
}
