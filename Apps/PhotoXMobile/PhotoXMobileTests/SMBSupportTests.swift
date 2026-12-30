import Foundation
import PhotoXFiles
import PhotoXSMB
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// Saved servers' SMB rules without a server: URLs, names, paths, errors.
@MainActor
struct SMBSupportTests {
    @Test func urlsCarryOnlyThePathInsideTheShare() {
        let url = SMBFileSystem.url("Photos/2026 12 20")
        #expect(url.scheme == "photox-smb")
        #expect(url.host() == "direct")
        #expect(SMBFileSystem.path(url) == "Photos/2026 12 20")
        #expect(SMBFileSystem.path(url.appending(path: "DSC00001.ARW")) == "Photos/2026 12 20/DSC00001.ARW")
        #expect(SMBFileSystem.path(SMBFileSystem.url("")) == "")
    }

    @Test func aServerIDThatIsANameShowsAsText() {
        #expect(SMBSupport.serverIDText(String(repeating: "41", count: 16)) == String(repeating: "A", count: 16))
        // "NAS" padded with zeros.
        #expect(SMBSupport.serverIDText("4e415331" + String(repeating: "00", count: 12)) == "NAS1")
        #expect(SMBSupport.serverIDText("9f3a00c1d2e4f5061728394a5b6c7d8e") == nil)
        #expect(SMBSupport.groupedServerID("000102030405060708090a0b0c0d0e0f") == "00010203 04050607 08090a0b 0c0d0e0f")
    }

    @Test func encryptionRefusalsAreNamedNotBlamedOnTheNetwork() {
        let refused = SMBError(operation: "connect", name: "photos", code: EACCES, status: 0, disconnected: true,
                               message: "Server requires encryption on dialect 0x0210, which has no encryption")
        #expect(SMBSupport.explain(refused).hasPrefix("The server requires encryption PhotoX can’t do"))
        let lost = SMBError(operation: "connect", name: "photos", code: ECONNREFUSED, status: 0, disconnected: true,
                            message: "Connection refused")
        #expect(SMBSupport.explain(lost).hasPrefix("Couldn’t reach the server"))
    }

    @Test func aLockedAccountIsntCalledAWrongPassword() {
        let locked = SMBError(operation: "connect", name: "photos", code: EAUTH, status: SMBStatus.accountLockedOut)
        #expect(SMBSupport.explain(locked) == "The server refused the sign-in: account locked.")
        let wrong = SMBError(operation: "connect", name: "photos", code: EAUTH, status: SMBStatus.logonFailure)
        #expect(SMBSupport.explain(wrong) == "The server refused the user name or password.")
    }

    @Test func photosAreRAWAndHIFOnly() {
        #expect(SMBSupport.isPhoto("DSC00001.ARW"))
        #expect(SMBSupport.isPhoto("DSC00001.HIF"))
        #expect(!SMBSupport.isPhoto("DSC00001.xmp"))
        #expect(!SMBSupport.isPhoto("._DSC00001.ARW"))
    }

    @Test func pathsAreCleanedOrRefused() {
        #expect(SMBSupport.cleanPath("/Photos//2026/") == "Photos/2026")
        #expect(SMBSupport.cleanPath("") == "")
        #expect(SMBSupport.cleanPath("a/../b") == nil)
        #expect(SMBSupport.cleanPath("a/./b") == nil)
        #expect(SMBSupport.cleanPath("a\\b") == nil)
        #expect(SMBSupport.cleanPath("a:b") == nil)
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
        // A clip with its proxy, thumbnail and XML is one video, no photo.
        let mixed = SMBFolderSummary.of(["C0001.MP4", "C0001S03.MP4", "C0001T01.JPG", "C0001M01.XML", "DSC1.JPG"].map(file))
        #expect(mixed == SMBFolderSummary(photos: 1, videos: 1, folders: 0, otherFiles: 2) && mixed.text == "1 photo · 1 video")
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

    /// What Labs → Direct SMB kept on the device goes at launch; nothing
    /// else does.
    @Test func theDirectSMBPrototypesStateIsForgotten() throws {
        let defaults = UserDefaults(suiteName: "SMBSupportTests-\(UUID())")!
        defaults.set(["host": "nas.example"], forKey: "labs.directSMB")
        defaults.set("16:524288", forKey: "labs.directSMB.readPlan")
        defaults.set(true, forKey: "kept")
        let folder = FileManager.default.temporaryDirectory.appending(path: "SMBSupportTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["smb-transfer.json", "smb-transfer-record.json", "kept.json"] {
            try Data("{}".utf8).write(to: folder.appending(path: name))
        }
        AppModel.forgetDirectSMBPrototype(defaults: defaults, folder: folder)
        #expect(defaults.object(forKey: "labs.directSMB") == nil && defaults.object(forKey: "labs.directSMB.readPlan") == nil)
        #expect(defaults.bool(forKey: "kept"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["kept.json"])
    }
}

/// Against a throwaway SMB test server on this Mac (the simulator shares
/// its loopback), only when TEST_RUNNER_PHOTOX_SMB_TEST
/// (`127.0.0.1:port:share:user:password`) and TEST_RUNNER_PHOTOX_SMB_TEST_ROOT
/// (the local folder it serves, with `shoot/` and an empty `scratch/`)
/// are set. Writes only under `scratch/`, and removes what it made.
enum SMBTestServer {
    static var target: (server: SMBServer, password: String, root: URL)? {
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["PHOTOX_SMB_TEST"], let root = env["PHOTOX_SMB_TEST_ROOT"] else { return nil }
        let parts = spec.split(separator: ":", maxSplits: 4).map(String.init)
        guard parts.count == 5, parts[0] == "127.0.0.1", let port = Int(parts[1]) else { return nil }
        return (SMBServer(host: parts[0], port: port, share: parts[2], user: parts[3]), parts[4], URL(filePath: root))
    }
}

/// `just mobile-unit` starts a test server and says so
/// (PHOTOX_SMB_TEST_REQUIRED): then the server's tests have to run, not skip.
@Test func theTestServerIsNamedWhenRequired() {
    if ProcessInfo.processInfo.environment["PHOTOX_SMB_TEST_REQUIRED"] == "1" {
        #expect(SMBTestServer.target != nil, "PHOTOX_SMB_TEST(_ROOT) missing or not 127.0.0.1")
    }
}

/// One test at a time: they share `scratch/`, and the test server takes
/// only a few connects at once.
@Suite(.serialized, .enabled(if: SMBTestServer.target != nil))
struct SMBServerTests {
    private var t: (server: SMBServer, password: String, root: URL) { SMBTestServer.target! }

    /// A saved server reads what Files (here: the same folder, locally) reads.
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

    /// A sidecar folder on a server touches only sidecar names inside its
    /// folder: never a photo, never a path out of it, never over a sidecar
    /// that's there; it removes only PhotoX's own temp files.
    @Test func sidecarWritesTouchOnlySidecarNames() throws {
        let pool = SMBPool(server: t.server, password: t.password, size: 1, timeout: 5)
        defer { pool.disconnect() }
        let local = t.root.appending(path: "scratch/sidecars-\(UUID().uuidString.prefix(8))")
        let fm = FileManager.default
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: local) }
        try Data(repeating: 7, count: 10).write(to: local.appending(path: "DSC00001.HIF"))
        let folder = SMBSidecarFolder(pool: pool, path: "scratch/\(local.lastPathComponent)")
        #expect(throws: FileSystemError.self) { _ = try folder.createNew("DSC00002.HIF", contents: Data([1])) }
        #expect(throws: FileSystemError.self) { _ = try folder.createNew("../DSC00001.xmp", contents: Data([1])) }
        #expect(throws: FileSystemError.self) { _ = try folder.createNew("a\\DSC00001.xmp", contents: Data([1])) }
        #expect(throws: FileSystemError.self) { try folder.remove("DSC00001.HIF") }
        #expect(try folder.read("DSC00001.xmp") == nil)
        #expect(try folder.exists("DSC00001.xmp") == false)
        _ = try folder.createNew("DSC00001.xmp", contents: Data("a".utf8))
        #expect(throws: FileSystemError.self) { try folder.remove("DSC00001.xmp") }
        do {
            _ = try folder.createNew("DSC00001.xmp", contents: Data("b".utf8))
            Issue.record("created over an existing sidecar")
        } catch {
            #expect(error.operation == .create && error.code == EEXIST)
        }
        _ = try folder.createNew(".DSC00001.xmp.photox-next", contents: Data("b".utf8))
        try folder.rename(".DSC00001.xmp.photox-next", to: "DSC00001.xmp", replacing: true)
        #expect(try folder.read("DSC00001.xmp") == Data("b".utf8))
        #expect(try folder.exists(".DSC00001.xmp.photox-next") == false)
        // The one removal: PhotoX's own temp file.
        _ = try folder.createNew(".DSC00001.xmp.photox-next", contents: Data("c".utf8))
        try folder.remove(".DSC00001.xmp.photox-next")
        #expect(try folder.exists(".DSC00001.xmp.photox-next") == false)
        #expect(try folder.fingerprint(of: "DSC00001.xmp")?.size == 1)
        #expect(throws: FileSystemError.self) { _ = try folder.fingerprint(of: "../DSC00001.xmp") }
        #expect(try Data(contentsOf: local.appending(path: "DSC00001.HIF")) == Data(repeating: 7, count: 10))
        #expect(try Set(fm.contentsOfDirectory(atPath: local.path)) == ["DSC00001.HIF", "DSC00001.xmp"])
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
}
