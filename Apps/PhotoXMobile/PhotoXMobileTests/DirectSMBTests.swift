import Foundation
import PhotoXFiles
import PhotoXLabs
import PhotoXSMB
import Testing
@testable import PhotoXMobile

/// Labs → Direct SMB without a server: URLs, folder rules.
@MainActor
struct DirectSMBTests {
    @Test func urlsCarryOnlyThePathInsideTheShare() {
        let url = SMBFileSystem.url("Photos/2026 12 20")
        #expect(url.scheme == "photox-smb")
        #expect(url.host() == "direct")
        #expect(SMBFileSystem.path(url) == "Photos/2026 12 20")
        #expect(SMBFileSystem.path(url.appending(path: "DSC00001.ARW")) == "Photos/2026 12 20/DSC00001.ARW")
        #expect(SMBFileSystem.path(SMBFileSystem.url("")) == "")
    }

    @Test func encryptionRefusalsAreNamedNotBlamedOnTheNetwork() {
        let refused = SMBError(operation: "connect", name: "photos", code: EACCES, status: 0, disconnected: true,
                               message: "Server requires encryption on dialect 0x0210, which has no encryption")
        #expect(DirectSMBModel.explain(refused).hasPrefix("The server requires encryption PhotoX can’t do"))
        let lost = SMBError(operation: "connect", name: "photos", code: ECONNREFUSED, status: 0, disconnected: true,
                            message: "Connection refused")
        #expect(DirectSMBModel.explain(lost).hasPrefix("Couldn’t reach the server"))
    }

    @Test func photosAreRAWAndHIFOnly() {
        #expect(DirectSMBModel.isPhoto("DSC00001.ARW"))
        #expect(DirectSMBModel.isPhoto("DSC00001.HIF"))
        #expect(!DirectSMBModel.isPhoto("DSC00001.xmp"))
        #expect(!DirectSMBModel.isPhoto("._DSC00001.ARW"))
    }

    private func model(share: Bool = true) -> DirectSMBModel {
        let name = "DirectSMBTests-\(UUID())"
        return DirectSMBModel(defaults: UserDefaults(suiteName: name)!, resultsURL: nil, recordURL: nil,
                              isNetworkShare: { _ in share })
    }

    /// The network-share check runs off the main thread after a pick.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(100)) }

    @Test func pathsAreCleanedOrRefused() {
        #expect(DirectSMBModel.cleanPath("/Photos//2026/") == "Photos/2026")
        #expect(DirectSMBModel.cleanPath("") == "")
        #expect(DirectSMBModel.cleanPath("a/../b") == nil)
        #expect(DirectSMBModel.cleanPath("a/./b") == nil)
        #expect(DirectSMBModel.cleanPath("a\\b") == nil)
        #expect(DirectSMBModel.cleanPath("a:b") == nil)
    }

    /// The export never goes into the photo folder, inside it, the share's
    /// top level or a card, and needs the Dangerous gate and both scratch
    /// folders, checked in the model.
    @Test func theScratchFolderIsNeverThePhotoFolder() async throws {
        let m = model()
        let temp = FileManager.default.temporaryDirectory
        m.nativeFolder = temp.appending(path: "share/shoot")
        m.nativeScratch = temp.appending(path: "share/scratch")
        try await settle()
        m.folder = "shoot"
        m.scratch = "scratch"
        #expect(m.exportProblem != nil, "not allowed yet")
        m.dangerousAllowed = true
        #expect(m.exportProblem == nil)
        for scratch in ["shoot", "Shoot", "shoot/inside", "SHOOT/inside", "", "x/../shoot", "a\\b"] {
            m.scratch = scratch
            #expect(m.exportProblem != nil, "scratch \(scratch)")
        }
        m.scratch = "scratch"
        m.folder = ""
        #expect(m.exportProblem != nil, "photo folder at the top level")
        m.folder = "shoot"
        m.nativeScratch = temp.appending(path: "share/shoot/inside")
        try await settle()
        #expect(m.exportProblem != nil)
        m.nativeScratch = temp.appending(path: "share/Shoot")
        try await settle()
        #expect(m.exportProblem != nil)
        m.nativeScratch = nil
        #expect(m.exportProblem != nil)
    }

    /// Not a network share as far as the system can tell (a card, or it
    /// can't say): refused.
    @Test func theScratchFolderHasToBeOnANetworkShare() async throws {
        let m = model(share: false)
        m.dangerousAllowed = true
        let temp = FileManager.default.temporaryDirectory
        m.nativeFolder = temp.appending(path: "share/shoot")
        m.nativeScratch = temp.appending(path: "share/scratch")
        try await settle()
        m.folder = "shoot"
        m.scratch = "scratch"
        #expect(m.exportProblem != nil)
    }

    @Test func theFormIsRememberedButNotThePassword() {
        let defaults = UserDefaults(suiteName: "DirectSMBTests-\(UUID())")!
        let a = DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil)
        a.host = "nas.local"
        a.share = "photos"
        a.user = "someone"
        a.password = "secret-\(UUID())"
        a.folder = "shoot"
        let b = DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil)
        #expect(b.host == "nas.local" && b.share == "photos" && b.user == "someone" && b.folder == "shoot")
        #expect(b.password.isEmpty)
        let saved = defaults.dictionary(forKey: DirectSMBModel.formKey) ?? [:]
        #expect(!saved.values.contains { ($0 as? String)?.hasPrefix("secret-") == true })
    }

    @Test func theReadSettingIsRemembered() {
        let defaults = UserDefaults(suiteName: "DirectSMBTests-\(UUID())")!
        #expect(DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan == DirectSMBModel.defaultReadPlan)
        #expect(DirectSMBModel.defaultReadPlan.label == "16 × 512 KB")
        DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan = SMBReadPlan(pieces: 4, pieceSize: 2 << 20)
        #expect(DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan == SMBReadPlan(pieces: 4, pieceSize: 2 << 20))
        DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan = SMBReadPlan(pieces: 16, pieceSize: 256 << 10)
        #expect(DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan == SMBReadPlan(pieces: 16, pieceSize: 256 << 10))
        // Every plan the comparison runs can be chosen, the 16 × ones too.
        #expect(DirectSMBModel.choosablePlans == ReadSweep.plans)
        // Only plans the app's pool can run are offered.
        #expect(DirectSMBModel.choosablePlans.allSatisfy { $0.pieces <= DirectSMBModel.poolSize })
        #expect(DirectSMBModel.choosablePlans.contains(DirectSMBModel.defaultReadPlan))
        defaults.set("32:1048576:0", forKey: DirectSMBModel.readPlanKey)
        #expect(DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan == DirectSMBModel.defaultReadPlan)
        // A setting the picker doesn't offer falls back to the default.
        defaults.set("3:12345", forKey: DirectSMBModel.readPlanKey)
        #expect(DirectSMBModel(defaults: defaults, resultsURL: nil, recordURL: nil).readPlan == DirectSMBModel.defaultReadPlan)
    }

    @Test func readSettingsSummariesAreMiddleFastestSlowest() {
        #expect(ReadSweep.change(-0.6) == "−1 MB" && ReadSweep.change(0.4) == "no change" && ReadSweep.change(12.2) == "+12 MB")
        #expect(ReadSweep.summary([]) == "–")
        #expect(ReadSweep.summary([80]) == "80.0")
        #expect(ReadSweep.summary([79.5, 140, 120.2]) == "120 (140–79.5)")
        #expect(ReadSweep.summary([60, 80, 100, 140]) == "90.0 (140–60.0)")
        var sweep = ReadSweep(rounds: 1)
        sweep.rows = [ReadSweep.Row(label: SMBReadPlan.oneAtATime.label, raw: [80], compressed: [60])]
        let text = sweep.text(header: [("Device", "iPhone19,4")], current: .oneAtATime)
        #expect(text.contains("1 × largest (in use)") && text.contains("Device: iPhone19,4"))
    }
}

/// Against a throwaway SMB test server on this Mac (the simulator shares
/// its loopback), only when TEST_RUNNER_PHOTOX_SMB_TEST
/// (`127.0.0.1:port:share:user:password`) and TEST_RUNNER_PHOTOX_SMB_TEST_ROOT
/// (the local folder it serves, with `shoot/` and an empty `scratch/`)
/// are set. Writes only under `scratch/`, and removes what it made.
enum DirectSMBTestServer {
    static var target: (server: SMBServer, password: String, root: URL)? {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["PHOTOX_SMB_TEST"], let root = env["PHOTOX_SMB_TEST_ROOT"] else { return nil }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, parts[0] == "127.0.0.1", let port = Int(parts[1]) else { return nil }
        return (SMBServer(host: parts[0], port: port, share: parts[2], user: parts[3]), parts[4], URL(filePath: root))
    }
}

/// One test at a time: they share `scratch/`, and the test server takes
/// only a few connects at once.
@Suite(.serialized, .enabled(if: DirectSMBTestServer.target != nil))
struct DirectSMBServerTests {
    private var t: (server: SMBServer, password: String, root: URL) { DirectSMBTestServer.target! }

    /// Direct SMB reads what Files (here: the same folder, locally) reads.
    @Test func theFileSystemReadsTheSameAsLocal() throws {
        let fs = SMBFileSystem(pool: SMBPool(server: t.server, password: t.password, size: 2, timeout: 5))
        let local = LocalFileSystem()
        let folder = SMBFileSystem.url("shoot"), localFolder = t.root.appending(path: "shoot")
        let names = try fs.names(in: folder)
        #expect(Set(names) == Set(try local.names(in: localFolder)))
        for name in names.prefix(3) {
            let a = try fs.fingerprint(of: folder.appending(path: name))
            let b = try local.fingerprint(of: localFolder.appending(path: name))
            #expect(a.name == b.name && a.size == b.size)
            #expect(try fs.read(folder.appending(path: name), offset: 0, length: 4096)
                == local.read(localFolder.appending(path: name), offset: 0, length: 4096))
        }
        #expect(throws: FileSystemError.self) { try fs.read(folder.appending(path: "no-such-file"), offset: 0, length: 1) }
    }

    /// Every read setting, and Files (here: the same folder, locally),
    /// reads the files whole with no errors.
    @Test func theReadSettingsComparisonRunsEverySetting() {
        let wide = ReadSweep.plans.map(\.pieces).max() ?? 16
        let pool = SMBPool(server: t.server, password: t.password, size: wide, timeout: 5)
        defer { pool.disconnect() }
        let sweep = ReadSweep.run(pool: pool, folder: "shoot", filesFolder: t.root.appending(path: "shoot"), rounds: 2,
                                  cancelled: { false })
        #expect(sweep.error == nil, "\(sweep.error ?? "")")
        #expect(sweep.rows.map(\.label) == ReadSweep.plans.map(\.label) + ["Files"])
        #expect(sweep.notes.contains { $0.0 == "Connections" && $0.1 == "\(wide) of \(wide) made" })
        #expect(!sweep.notes.contains { $0.0 == "Not run" })
        // Fewer connections than a plan needs: that plan is left out, and
        // the result says so (never run narrower under its label).
        let narrow = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { narrow.disconnect() }
        let fewer = ReadSweep.run(pool: narrow, folder: "shoot", filesFolder: t.root.appending(path: "shoot"), rounds: 1,
                                  cancelled: { false })
        #expect(fewer.rows.map(\.label) == ReadSweep.plans.filter { $0.pieces <= 8 }.map(\.label) + ["Files"])
        #expect(fewer.notes.contains { $0.0 == "Not run" && $0.1.contains("16 × 1 MB") })
        for row in sweep.rows {
            #expect(row.raw.count == 2 && row.compressed.count == 2 && (row.raw + row.compressed).allSatisfy { $0 > 0 }, "\(row.label)")
        }
        // A Files folder that isn't the same one is refused, not timed.
        let other = ReadSweep.run(pool: pool, folder: "shoot", filesFolder: t.root.appending(path: "scratch"), rounds: 1,
                                  cancelled: { false })
        #expect(other.error?.contains("isn’t the same folder") == true && other.rows.isEmpty)
    }

    /// The write comparison through direct SMB: written in pieces (sized
    /// first) and one at a time, read back the same, nothing left. (This
    /// test server drops writes past a file's end, so "grown" is left to
    /// real servers.)
    @Test func theWriteComparisonWritesReadsBackAndCleansUp() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        pool.connectAll()
        let ways = [
            WriteSweep.Way(label: "one", route: SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch")),
            WriteSweep.Way(label: "pieces", route: SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch",
                                                                     plan: SMBReadPlan(pieces: 4, pieceSize: 64 * 1024))),
        ]
        let store = TransferRecordStore(url: nil)
        let result = WriteSweep.run(ways, fileSizes: [300_000, 700_000], rounds: 2, store: store, cancelled: { false })
        for row in result.rows {
            #expect(row.sameBytes && row.errors.isEmpty && row.writeMBps.count == 2, "\(row.label): \(row.errors)")
        }
        #expect(result.leftBehind.isEmpty && store.load() == nil)
        #expect(try pool.use { try $0.list("scratch") }.isEmpty)
    }

    /// "Grown": this test server drops writes past a file's end, so the
    /// bytes don't come back the same; it says so, shows no speed, and
    /// still leaves nothing behind.
    @Test func aWayThatLosesBytesSaysSoAndCleansUp() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 8, timeout: 5)
        defer { pool.disconnect() }
        pool.connectAll()
        let grown = SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch",
                                     plan: SMBReadPlan(pieces: 4, pieceSize: 64 * 1024), sizedFirst: false)
        let store = TransferRecordStore(url: nil)
        let result = WriteSweep.run([WriteSweep.Way(label: "grown", route: grown)], fileSizes: [500_000], rounds: 1,
                                    store: store, cancelled: { false })
        #expect(!result.rows[0].sameBytes)
        #expect(WriteSweep.text(result, header: []).contains("grown                         –"))
        #expect(result.leftBehind.isEmpty && store.load() == nil)
        #expect(try pool.use { try $0.list("scratch") }.isEmpty)
    }

    /// The whole transfer benchmark, local route against direct SMB, with
    /// export: no errors, everything read back the same, nothing left.
    @Test func theTransferBenchmarkRunsBothWaysAndCleansUp() async throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 4, timeout: 5)
        pool.connectAll()
        // Pieces small enough that reads and writes split even here.
        let direct = SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch",
                                      plan: SMBReadPlan(pieces: 4, pieceSize: 64 * 1024))
        let files = LocalTransferRoute(photoFolder: t.root.appending(path: "shoot"), scratch: t.root.appending(path: "scratch"))
        var plan = TransferPlan()
        plan.rounds = 2
        plan.statCount = 2
        plan.headCount = 2
        plan.parallelCount = 2
        plan.wholeHIF = 1
        plan.wholeRAW = 1
        plan.exportHIF = 2
        plan.exportRAW = 1
        let store = TransferRecordStore(url: nil)
        let result = await TransferBenchmark.run([files, direct], plan: plan, export: true, warmRoute: direct, store: store)
        #expect(result.error == nil)
        #expect(result.sameFolder == true)
        for route in result.routes {
            #expect(route.errors.isEmpty, "\(route.label): \(route.errors)")
            #expect(route.verified == true)
            #expect(route.foreign.isEmpty)
            #expect(route.exportMBps.count == 2)
        }
        #expect(result.routes[0].exportSyncMs.count == 6)
        #expect(result.routes[1].exportSyncMs.isEmpty)
        #expect(store.load() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "scratch").path).isEmpty)
    }

    /// A route refuses anything outside its run folder, whatever it's given.
    @Test func theDirectRouteRefusesOtherPaths() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 1, timeout: 5)
        let direct = SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: t.root.appending(path: "shoot").path).first)
        #expect(throws: FileSystemError.self) { try direct.removeFile("../shoot/\(name)") }
        #expect(throws: FileSystemError.self) { try direct.removeFile(name) }
        #expect(throws: FileSystemError.self) { try direct.makeFolder("elsewhere") }
        #expect(FileManager.default.fileExists(atPath: t.root.appending(path: "shoot/\(name)").path))
    }
}
