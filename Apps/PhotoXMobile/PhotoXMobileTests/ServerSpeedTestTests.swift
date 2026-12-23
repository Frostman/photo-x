import Foundation
import PhotoXSMB
import Testing
@testable import PhotoXMobile

/// The speed test's own rules, without a server.
struct ServerSpeedTestTests {
    private let a = SMBReadPlan(pieces: 16, pieceSize: 512 << 10), b = SMBReadPlan(pieces: 8, pieceSize: 1 << 20)
    private let c = SMBReadPlan.oneAtATime

    @Test func theMiddleRoundAndTheFastestSetting() {
        #expect(SpeedTestResult.Sample.middle([30, 10, 20]) == 20)
        #expect(SpeedTestResult.Sample.middle([]) == nil)
        // Best read wins.
        var result = SpeedTestResult(date: Date(), samples: [
            .init(plan: a, writeMBps: [50, 50, 50], readMBps: [100, 101, 99]),
            .init(plan: b, writeMBps: [90, 90, 90], readMBps: [120, 121, 119]),
            .init(plan: c, writeMBps: [20, 20, 20], readMBps: [30, 30, 30]),
        ])
        #expect(result.fastest == b)
        // Reads within 2%: the better write breaks the tie.
        result.samples[0].readMBps = [119, 120, 120]
        result.samples[0].writeMBps = [95, 95, 95]
        #expect(result.fastest == a)
        // Nothing measured: none.
        #expect(SpeedTestResult(date: Date(), samples: [.init(plan: a)]).fastest == nil)
    }

    @Test func onlyItsOwnFolderAndFilesAreItsOwn() {
        let record = SpeedTestRecord(server: UUID(), share: "photos", folder: "scratch/empty", run: "ab12cd34", made: [])
        #expect(record.top == "scratch/empty/photox-speed-ab12cd34")
        #expect(ServerSpeedTest.isOwn(record.top, of: record))
        #expect(ServerSpeedTest.isOwn(record.top + "/r0-p3-1.bin", of: record))
        for path in ["scratch/empty", "scratch/empty/other.bin", record.top + "/../x.bin", record.top + "/a/b.bin",
                     record.top + "/DSC00001.ARW", record.top + "/.bin", record.top + "/R0-P0-0.bin", record.top + "/x.y.bin", record.top + "/",
                     "scratch/empty/photox-speed-ab12cd345/x.bin", "x/" + record.top + "/r.bin"] {
            #expect(!ServerSpeedTest.isOwn(path, of: record), "\(path)")
        }
        // A share's top level, or a run tag that isn't one: nothing is.
        var top = record
        top.folder = ""
        #expect(!ServerSpeedTest.isOwn(top.top, of: top))
        var odd = record
        odd.run = "../../x"
        #expect(!ServerSpeedTest.isOwn(odd.top, of: odd))
    }

    @Test func aSavedServerKeepsItsLastTestAndOlderListsStillRead() throws {
        var server = SavedServer(host: "nas.local", user: "me")
        server.speedTest = SpeedTestResult(date: Date(timeIntervalSince1970: 1_800_000_000),
                                           samples: [.init(plan: a, writeMBps: [1], readMBps: [2])])
        let back = try JSONDecoder().decode(SavedServer.self, from: JSONEncoder().encode(server))
        #expect(back.speedTest == server.speedTest)
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","host":"nas.local","user":"me"}"#
        #expect(try JSONDecoder().decode(SavedServer.self, from: Data(old.utf8)).speedTest == nil)
    }

    @MainActor private func app() throws -> (AppModel, SavedServer, URL) {
        let temp = FileManager.default.temporaryDirectory.appending(path: "photox-speed-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        var server = SavedServer(name: "NAS", host: "nas.local", user: "me")
        server.speedTest = SpeedTestResult(date: Date(), samples: [.init(plan: a, writeMBps: [1], readMBps: [2])])
        try passwords.signedIn(server, password: "pw")
        let app = AppModel(journalURL: temp.appending(path: "journal.log"), labsURL: nil, cardTestURL: nil,
                           serversURL: temp.appending(path: "servers.json"), passwords: passwords)
        app.serverStore.save(server)
        return (app, server, temp)
    }

    /// Edit Server keeps the last test (a new name or speed); the result
    /// is remembered as soon as a test finishes, and Use switches the plan.
    @Test @MainActor func editingAServerKeepsItsLastSpeedTest() async throws {
        let (app, server, temp) = try app()
        defer { try? FileManager.default.removeItem(at: temp) }
        var draft = ServerDraft(server)
        draft.name = "Renamed"
        draft.plan = b
        #expect(await app.editServer(server.id, draft) == nil)
        #expect(app.serverStore.server(server.id)?.name == "Renamed")
        #expect(app.serverStore.server(server.id)?.speedTest == server.speedTest)
        let newer = SpeedTestResult(date: Date(), samples: [.init(plan: c, writeMBps: [3], readMBps: [4])])
        app.speedTested(server.id, newer)
        #expect(app.serverStore.server(server.id)?.speedTest == newer && app.serverStore.server(server.id)?.plan == b)
        app.useSpeedPlan(server.id, c)
        #expect(app.serverStore.server(server.id)?.plan == c)
    }

    /// A test's files still on the server (or a test running) keep Forget
    /// Server waiting; once gone, Forget removes the record too.
    @Test @MainActor func forgetWaitsForASpeedTestsFiles() async throws {
        let (app, server, temp) = try app()
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = app.speedTestStore(server.id)
        try store.save(SpeedTestRecord(server: server.id, share: "s", folder: "f", run: "ab12cd34", made: ["f/photox-speed-ab12cd34"]))
        #expect(app.forgetBlocked(server.id) != nil)
        store.clear()
        app.speedTestsRunning.insert(server.id)
        #expect(app.forgetBlocked(server.id) != nil)
        app.speedTestsRunning.remove(server.id)
        #expect(app.forgetBlocked(server.id) == nil)
        try store.save(SpeedTestRecord(server: server.id, share: "s", folder: "f", run: "ab12cd34", made: []))
        store.clear()
        #expect(await app.forgetServer(server.id, confirmed: []) == .forgotten)
        #expect(app.speedTestStore(server.id).load() == nil)
    }

    @Test func theRecordStoreKeepsOneRecord() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "speed-\(UUID().uuidString)/s.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = SpeedTestRecordStore(url: url)
        #expect(store.load() == nil)
        let record = SpeedTestRecord(server: UUID(), share: "s", folder: "f", run: "ab12cd34", made: ["f/photox-speed-ab12cd34"])
        try store.save(record)
        #expect(SpeedTestRecordStore(url: url).load() == record)
        store.clear()
        #expect(store.load() == nil)
    }
}

/// Against the test server (see `DirectSMBTestServer`), one at a time with
/// the other server tests. Small files: the test server is slow.
extension DirectSMBServerTests {
    private var plans: [SMBReadPlan] { [SMBReadPlan(pieces: 4, pieceSize: 64 << 10), .oneAtATime] }

    private func speedPool() -> SMBPool {
        let t = DirectSMBTestServer.target!
        return SMBPool(server: t.server, password: t.password, size: ServerSpeedTest.poolSize(plans), timeout: 5)
    }

    private func emptyFolder() throws -> (path: String, local: URL) {
        let name = "speed-\(UUID().uuidString.prefix(8))"
        let local = DirectSMBTestServer.target!.root.appending(path: "scratch/\(name)")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
        return ("scratch/\(name)", local)
    }

    /// Every setting, every round, read back the same; then only the
    /// picked folder is left, empty, and nothing is recorded.
    @Test func theSpeedTestMeasuresEverySettingAndLeavesTheFolderAsItWas() throws {
        let (path, local) = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: local) }
        let pool = speedPool()
        defer { pool.disconnect() }
        let store = SpeedTestRecordStore(url: nil)
        let test = ServerSpeedTest(pool: pool, store: store, server: UUID(), share: DirectSMBTestServer.target!.server.share,
                                   folder: path, plans: plans, sizes: [300_000, 70_001], rounds: 3)
        let seen = Seen()
        let outcome = test.run { seen.add($0) }
        #expect(outcome.error == nil, "\(outcome.error ?? "")")
        let result = try #require(outcome.result)
        #expect(result.samples.map(\.plan) == plans)
        #expect(result.samples.allSatisfy { $0.writeMBps.count == 3 && $0.readMBps.count == 3 })
        #expect(result.fastest != nil)
        #expect(outcome.leftOver.isEmpty && outcome.foreign.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.path).isEmpty)
        #expect(store.load() == nil)
        #expect(seen.phases.contains(.cleaning))
    }

    /// Not empty, or a share's top level: refused before anything is made.
    @Test func theSpeedTestRefusesAFolderThatIsNotEmptyOrATopLevel() throws {
        let (path, local) = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: local) }
        try Data([1, 2, 3]).write(to: local.appending(path: ".DS_Store"))
        let pool = speedPool()
        defer { pool.disconnect() }
        let store = SpeedTestRecordStore(url: nil)
        let share = DirectSMBTestServer.target!.server.share
        for folder in [path, ""] {
            let outcome = ServerSpeedTest(pool: pool, store: store, server: UUID(), share: share, folder: folder, plans: plans,
                                          sizes: [1000], rounds: 1).run()
            #expect(outcome.result == nil && outcome.error != nil, "\(folder)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.path) == [".DS_Store"])
        #expect(store.load() == nil)
    }

    /// Stop: the files made so far are removed, and the folder is as it was.
    @Test func stoppingTheSpeedTestRemovesWhatItMade() throws {
        let (path, local) = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: local) }
        let pool = speedPool()
        defer { pool.disconnect() }
        let store = SpeedTestRecordStore(url: nil)
        let test = ServerSpeedTest(pool: pool, store: store, server: UUID(), share: DirectSMBTestServer.target!.server.share,
                                   folder: path, plans: plans, sizes: [200_000], rounds: 3)
        // Stopped once the first setting is being read: it stops before the next.
        let outcome = test.run { if case .round(_, _, _, .reading) = $0 { test.stop() } }
        #expect(outcome.stopped && outcome.result == nil)
        #expect(outcome.leftOver.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.path).isEmpty)
        #expect(store.load() == nil)
    }

    /// The share isn't there (gone, renamed, unmounted): nothing is known
    /// about the test's files, so the record stays and says why.
    @Test func aShareThatIsNotThereKeepsTheRecord() throws {
        let t = DirectSMBTestServer.target!
        var server = t.server
        server.share = "no-such-share"
        let pool = SMBPool(server: server, password: t.password, size: 1, timeout: 5)
        defer { pool.disconnect() }
        let store = SpeedTestRecordStore(url: nil)
        let record = SpeedTestRecord(server: UUID(), share: "no-such-share", folder: "scratch/x", run: "ab12cd34",
                                     made: ["scratch/x/photox-speed-ab12cd34", "scratch/x/photox-speed-ab12cd34/r0-p0-0.bin"])
        try store.save(record)
        let cleanup = ServerSpeedTest.cleanUp(record, pool: pool, store: store)
        #expect(cleanup.leftOver == record.made)
        #expect(cleanup.failure != nil)
        #expect(store.load() == record)
    }

    /// An earlier test cut short: its own files and folder are removed by
    /// name; something else put in its folder is left and named, and so is
    /// the folder holding it.
    @Test func anEarlierTestsLeftoversAreRemovedButNothingElse() throws {
        let (path, local) = try emptyFolder()
        defer { try? FileManager.default.removeItem(at: local) }
        var record = SpeedTestRecord(server: UUID(), share: DirectSMBTestServer.target!.server.share, folder: path,
                                     run: "ab12cd34", made: [])
        let top = local.appending(path: "photox-speed-ab12cd34")
        try FileManager.default.createDirectory(at: top, withIntermediateDirectories: false)
        record.made = [record.top, record.top + "/r0-p0-0.bin", record.top + "/r0-p0-1.bin"]
        try Data(count: 1000).write(to: top.appending(path: "r0-p0-0.bin"))   // the second was never made
        try Data(count: 10).write(to: top.appending(path: "notes.txt"))
        let store = SpeedTestRecordStore(url: nil)
        try store.save(record)
        let pool = speedPool()
        defer { pool.disconnect() }

        // A new test waits for the leftovers.
        let refused = ServerSpeedTest(pool: pool, store: store, server: record.server, share: record.share, folder: path,
                                      plans: plans, sizes: [1000], rounds: 1).run()
        #expect(refused.error != nil && refused.result == nil)

        var cleanup = ServerSpeedTest.cleanUp(record, pool: pool, store: store)
        #expect(cleanup.leftOver == [record.top] && cleanup.foreign == ["notes.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: top.path) == ["notes.txt"])
        #expect(store.load()?.made == [record.top])

        // Once that's gone, the folder goes too.
        try FileManager.default.removeItem(at: top.appending(path: "notes.txt"))
        cleanup = ServerSpeedTest.cleanUp(try #require(store.load()), pool: pool, store: store)
        #expect(cleanup.leftOver.isEmpty && cleanup.foreign.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: local.path).isEmpty)
        #expect(store.load() == nil)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [ServerSpeedTest.Phase] = []
    func add(_ phase: ServerSpeedTest.Phase) { lock.withLock { all.append(phase) } }
    var phases: [ServerSpeedTest.Phase] { lock.withLock { all } }
}
