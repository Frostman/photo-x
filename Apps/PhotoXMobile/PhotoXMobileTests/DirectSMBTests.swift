import Foundation
import PhotoXFiles
import PhotoXLabs
import PhotoXSMB
import PhotoXSidecar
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

    @Test func aServerIDThatIsANameShowsAsText() {
        #expect(DirectSMBView.asText(String(repeating: "41", count: 16)) == String(repeating: "A", count: 16))
        // "NAS" padded with zeros.
        #expect(DirectSMBView.asText("4e415331" + String(repeating: "00", count: 12)) == "NAS1")
        #expect(DirectSMBView.asText("9f3a00c1d2e4f5061728394a5b6c7d8e") == nil)
        #expect(DirectSMBView.grouped("000102030405060708090a0b0c0d0e0f") == "00010203 04050607 08090a0b 0c0d0e0f")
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

    /// Browsing: a RAW and its HIF/JPG are one photo; folders and other
    /// files are counted apart; names PhotoX can't put in a path are marked.
    @Test func folderSummariesCountPhotosByStem() {
        func file(_ name: String) -> SMBEntry { SMBEntry(name: name, isDirectory: false, size: 1, modified: .now) }
        func dir(_ name: String) -> SMBEntry { SMBEntry(name: name, isDirectory: true, size: 0, modified: .now) }
        let summary = SMBFolderSummary.of([file("DSC00001.ARW"), file("DSC00001.HIF"), file("dsc00002.jpg"), file("DSC00001.xmp"),
                                           file(".DS_Store"), dir("Selects"), dir(".hidden"), dir("@eaDir")])
        #expect(summary == SMBFolderSummary(photos: 2, folders: 1, otherFiles: 1))
        #expect(summary.text == "1 folder · 2 photos")
        #expect(SMBFolderSummary(otherFiles: 3).text == "3 files")
        #expect(SMBFolderSummary().text == "Empty")
        #expect(SMBFolderSummary(photos: 1906, folders: 2).text == "2 folders · \(1906.formatted()) photos")
        #expect(SMBBrowser.openable("2026-12-14 Shoot"))
        for name in ["", ".", "..", "a:b", "a\\b", " lead", "trail ", "a/b"] { #expect(!SMBBrowser.openable(name), "\(name)") }
        // New Folder: trimmed; nothing PhotoX couldn't open or wouldn't list.
        #expect(SMBBrowser.newFolderName("  Selects ") == "Selects")
        for name in ["", "  ", ".hidden", "@eaDir", "a/b", "a:b", "..", "a*", "a?", "a\"b", "a<b", "a>b", "a|b", "a\u{7}b", "Selects.",
                     String(repeating: "x", count: 256)] {
            #expect(SMBBrowser.newFolderName(name) == nil, "\(name)")
        }
        let place = SMBPlace(share: "Shoots", path: "")
        #expect(place.name == "Shoots" && place.child("2026").child("A").path == "2026/A")
        #expect(place.child("2026").child("A").trail == "Shoots › 2026 › A")
        #expect(place.child("2026").child("A").name == "A")
    }

    /// Browsing needs no share; a scratch folder can only come from the
    /// photo folder's share, inside it.
    @Test func browsingNeedsNoShareAndScratchStaysOnTheShare() {
        let model = DirectSMBModel(defaults: UserDefaults(suiteName: "DirectSMBTests-\(UUID())")!, resultsURL: nil, recordURL: nil)
        #expect(model.browseServer == nil && !model.canBrowse)
        model.host = "nas.example"
        #expect(model.server == nil, "no share")
        #expect(model.browseServer?.host == "nas.example" && model.canBrowse)
        model.port = "0"
        #expect(!model.canBrowse)
        model.port = "445"
        model.share = "Shoots"
        model.folder = "2026/Shoot"
        let empty = SMBFolderSummary(otherFiles: 2)
        #expect(model.canUseAsScratch(SMBPlace(share: "shoots", path: "Scratch"), holding: empty))
        #expect(!model.canUseAsScratch(SMBPlace(share: "Shoots", path: ""), holding: empty), "not the share's top level")
        #expect(!model.canUseAsScratch(SMBPlace(share: "Archive", path: "Scratch"), holding: empty), "another share")
        #expect(!model.canUseAsScratch(SMBPlace(share: "Shoots", path: "Scratch"), holding: SMBFolderSummary(photos: 1)))
        #expect(!model.canUseAsScratch(SMBPlace(share: "Shoots", path: "Scratch"), holding: SMBFolderSummary(folders: 1)))
        #expect(!model.canUseAsScratch(SMBPlace(share: "Shoots", path: "2026/shoot"), holding: empty), "the photo folder")
        #expect(!model.canUseAsScratch(SMBPlace(share: "Shoots", path: "2026/Shoot/Empty"), holding: empty), "inside it")
        model.chooseScratch(SMBPlace(share: "Archive", path: "Scratch"), holding: empty)
        #expect(model.scratch.isEmpty)
        model.startBrowsing()
        #expect(model.browser != nil && !model.canBrowse)
        model.chooseScratch(SMBPlace(share: "Shoots", path: "Scratch"), holding: empty)
        #expect(model.scratch == "Scratch" && model.browser == nil)
        // A photo folder on another share: the scratch path (a folder on
        // the old share) goes. (It connects: to a closed port on this Mac.)
        model.host = "127.0.0.1"
        model.port = "9"
        model.choose(SMBPlace(share: "Archive", path: "2025/Shoot"))
        #expect(model.share == "Archive" && model.folder == "2025/Shoot" && model.scratch.isEmpty)
        model.disconnect()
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

    /// Browsing: the share is listed; a folder lists its subfolders sorted,
    /// without hidden ones, each counted; what it holds itself; names PhotoX
    /// can't open are marked. The folders are made locally (in the served
    /// folder's scratch/) and removed after.
    @Test func browsingListsSharesFoldersAndCounts() async throws {
        let local = t.root.appending(path: "scratch/browse-\(UUID().uuidString.prefix(8))")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: local) }
        for folder in ["2026-a", "2026-b/inner", "empty", ".hidden", "@eaDir"] {
            try fm.createDirectory(at: local.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["2026-a/DSC00010.HIF", "2026-a/DSC00010.ARW", "2026-a/notes.txt", "DSC00020.JPG"] {
            try Data(repeating: 7, count: 1000).write(to: local.appending(path: file))
        }
        // A colon is fine in a file name here, never in a path PhotoX sends.
        let colon = (try? fm.createDirectory(at: local.appending(path: "a:b"), withIntermediateDirectories: false)) != nil

        let browser = await SMBBrowser(base: SMBServer(host: t.server.host, port: t.server.port, share: "", user: t.server.user),
                                       password: t.password)
        await browser.loadShares()
        guard case .loaded(let shares, _, _) = await browser.shares else {
            Issue.record("shares: \(await browser.shares)")
            return
        }
        #expect(shares.contains { $0.name.lowercased() == t.server.share.lowercased() }, "\(shares)")
        let place = SMBPlace(share: t.server.share, path: "scratch/\(local.lastPathComponent)")
        let listing = await browser.listing(for: place)
        await listing.load(await browser.pool(for: place.share))
        #expect(await listing.state == .loaded)
        let folders = await listing.folders
        #expect(folders.map(\.name) == ["2026-a", "2026-b"] + (colon ? ["a:b"] : []) + ["empty"])
        #expect(folders.map { $0.summary?.text } == ["1 photo", "1 folder"] + (colon ? [nil] : []) + ["Empty"])
        #expect(folders.first { $0.name == "a:b" }?.openable != true)
        #expect(await listing.here == SMBFolderSummary(photos: 1, folders: folders.count))
        #expect(await listing.countMs != nil)
        #expect(await browser.listing(for: place) === listing, "kept for Back")
        await browser.close()
    }

    /// New Folder makes one empty folder where the user is, listed at once
    /// (sorted, empty); a name that's there is refused, never replaced, and
    /// what was there is untouched.
    @Test func newFolderMakesAnEmptyFolderAndNeverReplacesOne() async throws {
        let local = t.root.appending(path: "scratch/new-\(UUID().uuidString.prefix(8))")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: local) }
        try fm.createDirectory(at: local.appending(path: "Kept"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 10).write(to: local.appending(path: "Kept/inside.txt"))
        try Data(repeating: 7, count: 10).write(to: local.appending(path: "a-file"))

        let browser = await SMBBrowser(base: SMBServer(host: t.server.host, port: t.server.port, share: "", user: t.server.user),
                                       password: t.password)
        let place = SMBPlace(share: t.server.share, path: "scratch/\(local.lastPathComponent)")
        let listing = await browser.listing(for: place)
        let pool = await browser.pool(for: place.share)
        await listing.load(pool)
        #expect(await listing.folders.map(\.name) == ["Kept"])

        let made = await browser.makeFolder(named: "Selects", in: listing)
        #expect((try? made.get()) == place.child("Selects"))
        var isFolder: ObjCBool = false
        #expect(fm.fileExists(atPath: local.appending(path: "Selects").path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(try fm.contentsOfDirectory(atPath: local.appending(path: "Selects").path).isEmpty)
        #expect(await listing.folders.map(\.name) == ["Kept", "Selects"])
        #expect(await listing.folders.last?.summary?.text == "Empty")

        // Listed already (any case), and only on the server: both refused.
        for name in ["kept", "a-file"] {
            guard case .failure(let error) = await listing.makeFolder(named: name, pool) else {
                Issue.record("made \(name) over what was there")
                continue
            }
            // A real server says it's there; the test server (impacket)
            // drops the connection on a refused create instead.
            #expect(error.code == EEXIST || (name == "a-file" && error.disconnected), "\(error)")
        }
        #expect(try fm.contentsOfDirectory(atPath: local.appending(path: "Kept").path) == ["inside.txt"])
        #expect(try Data(contentsOf: local.appending(path: "a-file")) == Data(repeating: 7, count: 10))

        // Made elsewhere since the listing: refused, and listed again.
        try fm.createDirectory(at: local.appending(path: "Elsewhere"), withIntermediateDirectories: false)
        #expect(await !listing.lists("Elsewhere"))
        guard case .failure(let error) = await listing.makeFolder(named: "Elsewhere", pool) else {
            Issue.record("made Elsewhere over what was there")
            return
        }
        #expect(error.code == EEXIST || error.disconnected, "\(error)")
        #expect(await listing.lists("Elsewhere"))
        #expect(await listing.folders.first { $0.name == "Kept" }?.summary?.text == "1 file", "counts kept")

        // Inside Kept: Back shows Kept with one folder more.
        let kept = await browser.listing(for: place.child("Kept"))
        await kept.load(pool)
        #expect(await (try? browser.makeFolder(named: "Inner", in: kept).get()) == place.child("Kept").child("Inner"))
        #expect(await listing.folders.first { $0.name == "Kept" }?.summary?.text == "1 folder")
        await browser.close()
    }

    /// A share that isn't there says so.
    @Test func browsingAMissingShareSaysSo() async {
        let browser = await SMBBrowser(base: SMBServer(host: t.server.host, port: t.server.port, share: "", user: t.server.user),
                                       password: t.password)
        let place = SMBPlace(share: "no-such-share", path: "")
        let listing = await browser.listing(for: place)
        await listing.load(await browser.pool(for: place.share))
        guard case .failed(let message) = await listing.state else {
            Issue.record("listed a missing share")
            return
        }
        #expect(!message.isEmpty)
        await browser.close()
    }

    /// Ratings saved the way the app saves them, by its real write queue
    /// and writer, over direct SMB (and locally, standing in for Files):
    /// every save lands, an interrupted save and a change made elsewhere
    /// are handled, nothing is left in scratch/.
    @Test func sidecarSavesLandOverDirectSMB() async throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 2, timeout: 5)
        defer { pool.disconnect() }
        let direct = try #require(SMBSidecarFileSystem(pool: pool, scratch: "scratch"))
        let localScratch = t.root.appending(path: "scratch")
        final class Host: SidecarQueueHost {
            func beginAccess(to folder: URL) {}
            func endAccess(to folder: URL) {}
            func beginBackgroundWork() {}
            func endBackgroundWork() {}
        }
        let ways = [
            SidecarSaveTest.Way(label: "Local", route: LocalTransferRoute(photoFolder: localScratch, scratch: localScratch),
                                fs: LocalFileSystem(), url: { localScratch.appending(path: $0) }, host: Host()),
            SidecarSaveTest.Way(label: "Direct", route: SMBTransferRoute(pool: pool, photoPath: "shoot", scratch: "scratch"),
                                fs: direct, url: { SMBFileSystem.url("scratch/" + $0) }, host: Host()),
        ]
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run(ways, photos: 3, rounds: 2, store: store, cancelled: { false })
        for row in result.rows {
            #expect(row.saved == 6 && row.asked == 6 && row.wrongOnDisk == 0, "\(row.label): \(row.errors)")
            #expect(row.leftoverHandled == true && row.conflictHandled == true, "\(row.label): \(row.errors)")
            // The test server has no `fruit` veto: a name starting with "_" saves.
            #expect(row.underscore == "saved", "\(row.label): \(row.underscore ?? "nil")")
        }
        #expect(result.passed && result.leftBehind.isEmpty && result.foreign.isEmpty, "\(result)")
        #expect(store.load() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: localScratch.path).isEmpty)
    }

    /// The SMB sidecar side opens only the benchmark's own run folders,
    /// and touches only sidecar names (removes only temp files).
    @Test func directSidecarWritesStayInTheBenchmarksFolders() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 1, timeout: 5)
        defer { pool.disconnect() }
        let fs = try #require(SMBSidecarFileSystem(pool: pool, scratch: "scratch"))
        #expect(SMBSidecarFileSystem(pool: pool, scratch: "") == nil, "never the share's top level")
        let volume = fs.identity
        for path in ["shoot", "scratch", "scratch/other", "scratch/photox-bench-abcd1234-files", "scratch/photox-bench-ABCD1234-direct",
                     "scratch/photox-bench-abcd1234-direct/../../shoot"] {
            #expect(throws: FileSystemError.self, "\(path)") {
                try fs.withFolder(SMBFileSystem.url(path), on: volume) { _ in }
            }
            #expect(try fs.volumeIdentity(of: SMBFileSystem.url(path)) == nil, "\(path)")
        }
        let run = "scratch/photox-bench-abcd1234-direct"
        try pool.use { try $0.makeFolder(run) }
        defer { try? pool.use { try $0.removeFolder(run) } }
        let other = VolumeIdentity(kind: .shareSource, value: "photox-smb://elsewhere:445/share")
        #expect(throws: FileSystemError.self) { try fs.withFolder(SMBFileSystem.url(run), on: other) { _ in } }
        try fs.withFolder(SMBFileSystem.url(run), on: volume) { folder in
            #expect(throws: FileSystemError.self) { _ = try folder.createNew("bench-1.HIF", contents: Data([1])) }
            #expect(throws: FileSystemError.self) { _ = try folder.createNew("../bench-1.xmp", contents: Data([1])) }
            #expect(try folder.read("bench-1.xmp") == nil)
            #expect(try folder.exists("bench-1.xmp") == false)
            _ = try folder.createNew("bench-1.xmp", contents: Data("a".utf8))
            #expect(throws: FileSystemError.self) { try folder.remove("bench-1.xmp") }
            do {
                _ = try folder.createNew("bench-1.xmp", contents: Data("b".utf8))
                Issue.record("created over an existing sidecar")
            } catch let error as FileSystemError {
                #expect(error.operation == .create && error.code == EEXIST)
            }
            _ = try folder.createNew(".bench-1.xmp.photox-next", contents: Data("b".utf8))
            try folder.rename(".bench-1.xmp.photox-next", to: "bench-1.xmp", replacing: true)
            #expect(try folder.read("bench-1.xmp") == Data("b".utf8))
            #expect(try folder.exists(".bench-1.xmp.photox-next") == false)
        }
        try pool.use { try $0.removeFile(run + "/bench-1.xmp") }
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
