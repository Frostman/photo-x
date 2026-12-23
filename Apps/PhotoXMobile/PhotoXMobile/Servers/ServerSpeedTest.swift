import Foundation
import PhotoXSMB

/// What a saved server's speed test measured (SR16, SV12): per setting, the
/// write and read speed of every round, in MB/s.
struct SpeedTestResult: Codable, Hashable, Sendable {
    struct Sample: Codable, Hashable, Sendable {
        var plan: SMBReadPlan
        var writeMBps: [Double] = []
        var readMBps: [Double] = []

        /// The middle round (with three: the median).
        var write: Double? { Self.middle(writeMBps) }
        var read: Double? { Self.middle(readMBps) }

        static func middle(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.sorted()[values.count / 2]
        }
    }

    var date: Date
    var samples: [Sample]

    func sample(_ plan: SMBReadPlan) -> Sample? { samples.first { $0.plan == plan } }

    /// Reads within this share of the best count as a tie, which the
    /// faster write breaks (culling is mostly reading).
    static let tie = 0.02

    /// The setting with the best read speed; among those within `tie` of
    /// it, the best write.
    var fastest: SMBReadPlan? {
        let measured = samples.filter { $0.read != nil }
        guard let best = measured.compactMap(\.read).max() else { return nil }
        return measured.filter { $0.read! >= best * (1 - Self.tie) }
            .max { ($0.write ?? 0) < ($1.write ?? 0) }?.plan
    }
}

/// What a speed test made on a server, saved before each thing is made, so
/// a test cut short (PhotoX quit, the connection lost) is cleaned up later:
/// exactly those names, nothing else.
struct SpeedTestRecord: Codable, Equatable, Sendable {
    var server: UUID
    var share: String
    /// The empty folder the user picked (never a share's top level).
    var folder: String
    var run: String
    /// Paths made, in order: the run folder first, then its files.
    var made: [String]

    /// `photox-speed-<run>` inside the picked folder.
    var top: String { "\(folder)/\(ServerSpeedTest.prefix)\(run)" }
}

/// One record per saved server, in a small JSON file (nil URL: in memory,
/// for tests).
final class SpeedTestRecordStore: @unchecked Sendable {
    private let url: URL?
    private var memory: SpeedTestRecord?
    private let lock = NSLock()

    init(url: URL?) {
        self.url = url
    }

    func load() -> SpeedTestRecord? {
        lock.withLock {
            guard let url else { return memory }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(SpeedTestRecord.self, from: data)
        }
    }

    func save(_ record: SpeedTestRecord) throws {
        try lock.withLock {
            guard let url else { memory = record; return }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
        }
    }

    func clear() {
        lock.withLock {
            memory = nil
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }
}

/// A saved server's speed test (Server → Test Speed…; CLAUDE.md invariant 5
/// names it). Inside an empty folder the user picked, never a share's top
/// level, it makes one `photox-speed-<run>` folder, writes synthetic files
/// there with every read and write setting and reads them back, three
/// rounds, then removes exactly what it made, by recorded name, one at a
/// time (never a folder with anything in it). Anything else found there is
/// left and reported. Every write and removal goes through `isOwn`, which
/// refuses any other path whatever the caller passes. Blocking: run it off
/// the main thread.
final class ServerSpeedTest: @unchecked Sendable {
    enum Phase: Equatable, Sendable {
        case checking
        case round(Int, of: Int, plan: SMBReadPlan, step: Step)
        case cleaning
    }
    enum Step: String, Sendable { case writing, reading }

    struct Outcome: Sendable {
        /// Nil when the test couldn't start or failed (see `error`).
        var result: SpeedTestResult?
        var stopped = false
        var error: String?
        /// The test's own files and folder it couldn't remove (still in the
        /// record, for Try Again).
        var leftOver: [String] = []
        /// Names in the run folder the test didn't make: left alone.
        var foreign: [String] = []
        /// The server's own refusal or the lost connection behind `error`
        /// (for the server's sign-in and identity state).
        var failure: SMBError?
    }

    /// What a cleanup left: the test's own paths still there, names it
    /// didn't make in its folder, and the failure that stopped it, if any.
    struct Cleanup: Sendable {
        var leftOver: [String] = []
        var foreign: [String] = []
        var failure: SMBError?
    }

    static let prefix = "photox-speed-"
    static let rounds = 3
    /// One RAW-sized and two HIF-sized files: 48 MB per setting.
    static let fileSizes = [30 << 20, 9 << 20, 9 << 20]

    private let pool: SMBPool
    private let store: SpeedTestRecordStore
    private let server: UUID
    private let share: String
    private let folder: String
    private let plans: [SMBReadPlan]
    private let sizes: [Int]
    private let rounds: Int
    private let stopLock = NSLock()
    private var stopFlag = false

    /// `pool`: a pool of the server's share (pinned like every other), with
    /// a connection more than the most pieces of any plan (a parallel write
    /// keeps one for the new file).
    init(pool: SMBPool, store: SpeedTestRecordStore, server: UUID, share: String, folder: String,
         plans: [SMBReadPlan] = SavedServer.plans, sizes: [Int] = ServerSpeedTest.fileSizes, rounds: Int = ServerSpeedTest.rounds) {
        self.sizes = sizes
        self.rounds = rounds
        self.pool = pool
        self.store = store
        self.server = server
        self.share = share
        self.folder = folder
        self.plans = plans
    }

    /// Connections the pool needs.
    static func poolSize(_ plans: [SMBReadPlan] = SavedServer.plans) -> Int { (plans.map(\.pieces).max() ?? 1) + 1 }

    /// Stops after the file in progress (between files, and between writing
    /// and reading); what was made is removed.
    func stop() { stopLock.withLock { stopFlag = true } }
    private var stopped: Bool { stopLock.withLock { stopFlag } }

    /// A fresh run tag: 8 lowercase letters and digits.
    static func newRun() -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0 ..< 8).map { _ in letters.randomElement()! })
    }

    /// A path the test may write or remove for `record`: its run folder, or
    /// a `.bin` file directly inside it whose name is letters, digits and
    /// dashes.
    static func isOwn(_ path: String, of record: SpeedTestRecord) -> Bool {
        guard !record.folder.isEmpty, record.run.count == 8,
              record.run.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }) else { return false }
        if path == record.top { return true }
        guard path.hasPrefix(record.top + "/") else { return false }
        let name = path.dropFirst(record.top.count + 1)
        return name.hasSuffix(".bin") && name.count > 4
            && name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == ".") }
            && !name.dropLast(4).contains(".")
    }

    func run(progress: @escaping @Sendable (Phase) -> Void = { _ in }) -> Outcome {
        var outcome = Outcome()
        progress(.checking)
        guard !folder.isEmpty else {
            outcome.error = "Pick a folder inside a shared folder, not the shared folder itself."
            return outcome
        }
        if store.load() != nil {
            outcome.error = "An earlier speed test didn’t finish removing its files. Remove them first."
            return outcome
        }
        let folder = folder
        do {
            let entries = try pool.use { try $0.list(folder) }
            guard entries.isEmpty else {
                outcome.error = "The folder isn’t empty (hidden files count). Pick an empty folder; New Folder makes one."
                return outcome
            }
        } catch {
            fail(error, into: &outcome)
            return outcome
        }

        var record = SpeedTestRecord(server: server, share: share, folder: folder, run: Self.newRun(), made: [])
        do {
            let top = record.top
            try make(top, in: &record) { try self.pool.use { try $0.makeFolder(top) } }
        } catch {
            fail(error, into: &outcome)
            // Refused outright: nothing was made. Otherwise (the connection
            // went) it may have been: cleaned up like any other run.
            if (error as? SMBError)?.disconnected == true {
                let cleanup = Self.cleanUp(record, pool: pool, store: store)
                outcome.leftOver = cleanup.leftOver
            } else {
                store.clear()
            }
            return outcome
        }

        let files = Self.syntheticFiles(sizes)
        let total = Double(files.reduce(0) { $0 + $1.count })
        var samples = plans.map { SpeedTestResult.Sample(plan: $0) }
        // Every connection made before timing (one at a time: some servers
        // refuse several connects at once), so no setting pays for them.
        pool.connectAll()
        rounds: for round in 0 ..< rounds {
            // Who goes first alternates, so a server warming up or a busy
            // moment doesn't favour one setting.
            let order = round % 2 == 0 ? Array(plans.indices) : Array(plans.indices.reversed())
            for p in order {
                if stopped { outcome.stopped = true; break rounds }
                let plan = plans[p]
                let paths = files.indices.map { "\(record.top)/r\(round)-p\(p)-\(String($0)).bin" }
                do {
                    progress(.round(round + 1, of: rounds, plan: plan, step: .writing))
                    var start = ProcessInfo.processInfo.systemUptime
                    for (path, data) in zip(paths, files) {
                        if stopped { outcome.stopped = true; break rounds }
                        try make(path, in: &record) { try self.pool.create(path, data: data, plan: plan) }
                    }
                    samples[p].writeMBps.append(Self.mbps(total, since: start))
                    progress(.round(round + 1, of: rounds, plan: plan, step: .reading))
                    start = ProcessInfo.processInfo.systemUptime
                    var same = true
                    for (path, data) in zip(paths, files) {
                        if stopped { outcome.stopped = true; break rounds }
                        let back = try pool.read(path, plan: plan, size: Int64(data.count))
                        same = same && back == data
                    }
                    samples[p].readMBps.append(Self.mbps(total, since: start))
                    guard same else {
                        outcome.error = "A test file read back differently from what was written."
                        break rounds
                    }
                    for path in paths { try remove(path, in: &record) }
                } catch {
                    fail(error, into: &outcome)
                    break rounds
                }
            }
        }

        progress(.cleaning)
        let cleanup = Self.cleanUp(record, pool: pool, store: store)
        outcome.leftOver = cleanup.leftOver
        outcome.foreign = cleanup.foreign
        if outcome.failure == nil { outcome.failure = cleanup.failure }
        if outcome.error == nil, !outcome.stopped {
            outcome.result = SpeedTestResult(date: Date(), samples: samples)
        }
        return outcome
    }

    private func fail(_ error: any Error, into outcome: inout Outcome) {
        outcome.error = Self.words(error)
        outcome.failure = error as? SMBError
    }

    /// The run folder isn't there (not: the share or server isn't).
    static func isNotFound(_ error: SMBError) -> Bool {
        error.operation != "connect" && !error.disconnected
            && (error.status == SMBStatus.objectNameNotFound || error.status == SMBStatus.objectPathNotFound)
    }

    /// Removes what `record` lists: the files it names that are in the run
    /// folder (listed first, so a file never made isn't looked for), then
    /// the run folder once nothing is left in it. Anything else in it stays
    /// and is named. The record keeps what couldn't be removed, and is
    /// cleared once nothing is left.
    static func cleanUp(_ record: SpeedTestRecord, pool: SMBPool, store: SpeedTestRecordStore) -> Cleanup {
        var record = record
        var cleanup = Cleanup()
        let top = record.top
        if record.made.contains(top), isOwn(top, of: record) {
            do {
                let names = Set(try pool.use { try $0.list(top) }.map(\.name))
                let ours = record.made.filter { $0 != top && isOwn($0, of: record) }
                cleanup.foreign = names.filter { !ours.contains("\(top)/\($0)") }.sorted()
                for path in ours.reversed() {
                    let name = String(path.dropFirst(top.count + 1))
                    if !names.contains(name) {
                        // Never made (the write failed before it was there).
                        record.made.removeAll { $0 == path }
                        continue
                    }
                    do {
                        try pool.use { try $0.removeFile(path) }
                        record.made.removeAll { $0 == path }
                    } catch {
                        cleanup.failure = error as? SMBError
                    }
                }
                if record.made == [top], cleanup.foreign.isEmpty {
                    do {
                        try pool.use { try $0.removeFolder(top) }
                        record.made = []
                    } catch {
                        cleanup.failure = error as? SMBError
                    }
                }
            } catch let error as SMBError where isNotFound(error) {
                // The run folder isn't there: nothing of the test's is.
                record.made = []
            } catch {
                cleanup.failure = error as? SMBError
            }
        } else {
            record.made = []
        }
        if record.made.isEmpty { store.clear() } else { try? store.save(record) }
        cleanup.leftOver = record.made
        return cleanup
    }

    // MARK: Own paths only

    /// Records `path`, then makes it. A name that turns out to be there
    /// already isn't the test's: it's dropped from the record again.
    private func make(_ path: String, in record: inout SpeedTestRecord, _ body: () throws -> Void) throws {
        guard Self.isOwn(path, of: record) else { throw SMBError(operation: "speed test", name: path, code: EPERM) }
        record.made.append(path)
        try store.save(record)
        do {
            try body()
        } catch let error as SMBError where error.code == EEXIST || error.status == SMBStatus.objectNameCollision {
            record.made.removeAll { $0 == path }
            try? store.save(record)
            throw error
        }
    }

    private func remove(_ path: String, in record: inout SpeedTestRecord) throws {
        guard Self.isOwn(path, of: record), path != record.top else { throw SMBError(operation: "speed test", name: path, code: EPERM) }
        try pool.use { try $0.removeFile(path) }
        record.made.removeAll { $0 == path }
        try store.save(record)
    }

    // MARK: Helpers

    /// Random bytes (no server compresses them), different in every file.
    static func syntheticFiles(_ sizes: [Int] = fileSizes) -> [Data] {
        sizes.map { size in
            var data = Data(count: size)
            data.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress { arc4random_buf(base, raw.count) }
            }
            return data
        }
    }

    static func mbps(_ bytes: Double, since start: Double) -> Double {
        let seconds = max(ProcessInfo.processInfo.systemUptime - start, 0.000_001)
        return bytes / seconds / 1_000_000
    }

    static func words(_ error: any Error) -> String {
        guard let error = error as? SMBError else { return "\(error)" }
        return SpeedTestWords.explain(error)
    }
}

/// Plain words for a failed call during the test (not tied to a view).
enum SpeedTestWords {
    static func explain(_ error: SMBError) -> String {
        if error.code == EPERM, error.operation == "speed test" { return "PhotoX stopped: a path outside its own test folder." }
        if error.status == SMBStatus.accessDenied { return "The server doesn’t let this user write here." }
        if error.status == SMBStatus.diskFull { return "The server is full." }
        if error.isNotTheSameServer { return "Another server answers at this address. PhotoX won’t write to it." }
        if error.disconnected { return "The connection to the server was lost (\(error.description))." }
        return "The server refused: \(error.description)."
    }
}
