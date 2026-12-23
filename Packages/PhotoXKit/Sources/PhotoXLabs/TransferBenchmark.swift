import Foundation
import PhotoXFiles
import PhotoXModel

/// One way to reach a share for the transfer benchmark: the Files app's
/// own SMB client (folders picked in Files) or PhotoX's direct SMB client.
/// The photo folder is only read. The scratch folder is written, only
/// under `photox-bench-<run>-<key>` (see `TransferBenchmark`).
public protocol TransferRoute: AnyObject, Sendable {
    /// Shown in results: "Files", "Direct SMB".
    var label: String { get }
    /// Short and stable, for folder names and records: "files", "direct".
    var key: String { get }
    /// The photo folder, read through this route.
    var photos: any FileSystem { get }
    var photoFolder: URL { get }

    // The scratch side. Paths are relative to the scratch folder, "/"
    // between components; every call is on a name the benchmark made.

    /// Makes one folder; fails if it exists.
    func makeFolder(_ path: String) throws
    /// Names directly inside a scratch folder (hidden ones too).
    func names(inScratch path: String) throws -> [String]
    /// Writes `data` as `name` in `folder` the way export does: a temp file
    /// (`ExportName.temp(for:run:)`), written, flushed and closed, renamed
    /// to `name` (never over anything), then the folder flushed where the
    /// route can. Fails if `name` exists.
    func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps
    func read(scratch path: String) throws -> Data
    /// Removes one file the benchmark made.
    func removeFile(_ path: String) throws
    /// Removes one empty folder the benchmark made.
    func removeFolder(_ path: String) throws
}

/// One export's steps, in milliseconds.
public struct TransferExportSteps: Sendable, Equatable {
    /// Creating the temp file, writing it and flushing it (closed after).
    public var writeMs: Double
    public var renameMs: Double
    /// Flushing the folder; nil where the route can't.
    public var syncMs: Double?

    public init(writeMs: Double, renameMs: Double, syncMs: Double?) {
        self.writeMs = writeMs
        self.renameMs = renameMs
        self.syncMs = syncMs
    }
}

/// One route's numbers over all rounds.
public struct TransferRouteResult: Codable, Sendable, Equatable {
    public var label: String
    public var listMs: [Double] = []
    public var statMs: [Double] = []
    /// 256 KB heads (the indexer's first read), one at a time.
    public var headMs: [Double] = []
    /// The same, `parallel` at a time: whole batch per round, and photos/s.
    public var parallelBatchMs: [Double] = []
    public var parallelPhotosPerSecond: [Double] = []
    public var hifMBps: [Double] = []
    public var rawMBps: [Double] = []
    // Export of synthetic files: each file's write (+flush), rename, folder
    // flush; overall MB/s including everything; reading it back.
    public var exportWriteMs: [Double] = []
    public var exportRenameMs: [Double] = []
    public var exportSyncMs: [Double] = []
    public var exportMBps: [Double] = []
    public var readBackMBps: [Double] = []
    /// Every file read back equal to what was written (nil: no export ran).
    public var verified: Bool?
    public var cleanupMs: [Double] = []
    /// Failed calls, as "operation: error" (no file names).
    public var errors: [String] = []
    /// Entries left in the scratch folder that the benchmark didn't make.
    public var foreign: [String] = []

    public init(label: String) {
        self.label = label
    }
}

/// A transfer benchmark run: the same reads (and exports) through every
/// route, in alternating order, on different photos each time.
public struct TransferResult: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var date: Date
    public var plan: TransferPlan
    public var routes: [TransferRouteResult]
    /// Photos in the folder, and whether each route listed the same names
    /// and the sampled sizes matched (the same folder both ways).
    public var photoCount = 0
    public var sameFolder: Bool?
    /// Photos were read more than once per route (too few in the folder).
    public var reusedPhotos = false
    public var exported = false
    public var stopped = false
    public var error: String?
    public var seconds = 0.0
    /// Free-form facts from the app: device, link, dialect, sizes.
    public var notes: [String: String] = [:]

    public init(date: Date, plan: TransferPlan, routes: [TransferRouteResult]) {
        self.date = date
        self.plan = plan
        self.routes = routes
    }
}

/// How much a run reads and writes.
public struct TransferPlan: Codable, Sendable, Equatable {
    /// Even, so each route goes first equally often (A B, B A, …).
    public var rounds = 4
    public var statCount = 20
    public var headCount = 20
    public var headBytes = 256 * 1024
    public var parallel = 4
    public var parallelCount = 20
    public var wholeHIF = 2
    public var wholeRAW = 1
    /// Synthetic files per export: HIF-sized and RAW-sized.
    public var exportHIF = 3
    public var exportRAW = 1
    /// Read the run's photos once through `warmRoute` before the first
    /// round, so every route starts with the server's cache equally warm.
    public var warm = true

    public init() {}

    /// Photos one route reads in one round.
    var perRound: Int { statCount + headCount + parallelCount + wholeHIF + wholeRAW }
}

/// The record of what a run made in a scratch folder, saved before each
/// thing is made, so a run cut short (crash, lost connection) can be
/// cleaned up later: exactly those names, nothing else.
public struct TransferRecord: Codable, Sendable, Equatable {
    public var run: String
    public var started: Date
    /// Per route key: the scratch folder's name (shown when asking to clean
    /// up) and every path made, in order.
    public var scratchNames: [String: String] = [:]
    public var made: [String: [String]] = [:]

    public init(run: String, started: Date) {
        self.run = run
        self.started = started
    }
}

/// Saves the record (see `CardTestStore` for the file handling).
public final class TransferRecordStore: @unchecked Sendable {
    private let url: URL?
    private var memory: TransferRecord?
    private let lock = NSLock()

    /// `url` nil keeps it in memory (tests).
    public init(url: URL?) {
        self.url = url
    }

    public func load() -> TransferRecord? {
        lock.withLock {
            guard let url else { return memory }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(TransferRecord.self, from: data)
        }
    }

    public func save(_ record: TransferRecord) throws {
        try lock.withLock {
            guard let url else { memory = record; return }
            let data = try JSONEncoder().encode(record)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    public func clear() {
        lock.withLock {
            memory = nil
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }
}

public enum TransferBenchmark {
    public enum Phase: Sendable, Equatable {
        case checking
        case warming(done: Int, total: Int)
        case round(Int, of: Int, route: String, step: String)
        case cleaning
    }

    /// `photox-bench-<run>-<key>`: never hidden, never starting with `._`.
    public static func runFolder(_ run: String, _ key: String) -> String { "photox-bench-\(run)-\(key)" }

    /// The scratch folder entries a run may have made: its own run folders.
    public static func isRunFolder(_ name: String, run: String) -> Bool {
        name.hasPrefix("photox-bench-\(run)-")
    }

    /// A fresh run tag: 8 lowercase letters and digits.
    public static func newRun() -> String { ExportName.newRun() }

    /// A path a route may write or remove: inside its own run folder
    /// (`photox-bench-<8 letters and digits>-<key>`), with no empty, ".",
    /// ".." or "\\" component. Routes refuse anything else, whatever the
    /// caller passes.
    public static func isOwnPath(_ path: String, key: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first else { return false }
        let prefix = "photox-bench-", suffix = "-" + key
        guard first.hasPrefix(prefix), first.hasSuffix(suffix) else { return false }
        let run = first.dropFirst(prefix.count).dropLast(suffix.count)
        guard run.count == 8, run.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }) else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") }
    }

    /// Runs `plan` through every route. `scratch` true: also export into
    /// each route's scratch folder and clean up after. Stops at
    /// cancellation, cleaning up what it made.
    public static func run(_ routes: [any TransferRoute], plan: TransferPlan, export: Bool, warmRoute: (any TransferRoute)?,
                           store: TransferRecordStore, scratchNames: [String: String] = [:],
                           clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async -> TransferResult {
        let start = clock()
        var result = TransferResult(date: Date(), plan: plan, routes: routes.map { TransferRouteResult(label: $0.label) })
        guard let first = routes.first else { return result }
        // One record at a time: an earlier run's leftovers come first.
        if export, store.load() != nil {
            result.error = "an earlier benchmark didn’t finish cleaning up: clean that up first"
            return result
        }
        progress(.checking)

        // The photos, and whether every route sees the same folder.
        let listing: [String]
        do {
            listing = try first.photos.names(in: first.photoFolder)
        } catch {
            result.error = "list: \(describe(error))"
            return result
        }
        let photos = listing.filter { !$0.hasPrefix(".") && PhotoFile.Role(fileName: $0).map { $0 == .raw || $0 == .compressed } == true }
            .sorted()
        result.photoCount = photos.count
        result.sameFolder = sameFolder(routes, photos: photos)
        guard !photos.isEmpty else {
            result.error = "no photos in the folder"
            return result
        }
        let raws = photos.filter { PhotoFile.Role(fileName: $0) == .raw }
        let compressed = photos.filter { PhotoFile.Role(fileName: $0) == .compressed }

        // Different photos for each route and round, in a fixed shuffle.
        var picker = Picker(all: photos, raws: raws, compressed: compressed)
        var sets: [[Selection]] = []
        for _ in 0 ..< plan.rounds {
            sets.append(routes.map { _ in picker.take(plan) })
        }
        result.reusedPhotos = picker.reused

        // The server's cache, warmed the same for everyone.
        // What each step will read: the first `headBytes` of the heads,
        // whole files only for the whole-file reads (stats read nothing).
        if plan.warm, let warmRoute {
            let selections = sets.flatMap { $0 }
            let warm = selections.flatMap { s in (s.heads + s.parallel).map { ($0, plan.headBytes) } + (s.hif + s.raw).map { ($0, Int.max) } }
            for (i, (name, length)) in warm.enumerated() {
                if Task.isCancelled { break }
                progress(.warming(done: i, total: warm.count))
                _ = try? warmRoute.photos.read(warmRoute.photoFolder.appending(path: name), offset: 0, length: length)
            }
        }

        let run = newRun()
        var record = TransferRecord(run: run, started: Date())
        record.scratchNames = scratchNames
        let sizes = export ? exportSizes(routes[0], compressed: compressed, raws: raws) : (hif: 0, raw: 0)
        result.exported = export

        for round in 0 ..< plan.rounds {
            if Task.isCancelled { result.stopped = true; break }
            // Alternate who goes first: A B, then B A.
            let order = round % 2 == 0 ? Array(routes.indices) : Array(routes.indices.reversed())
            for r in order {
                if Task.isCancelled { result.stopped = true; break }
                let route = routes[r]
                let step: @Sendable (String) -> Void = { progress(.round(round + 1, of: plan.rounds, route: route.label, step: $0)) }
                measureReads(route, sets[round][r], plan: plan, clock: clock, step: step, into: &result.routes[r])
                if export, !Task.isCancelled {
                    step("export")
                    measureExport(route, round: round, run: run, sizes: sizes, plan: plan, store: store, record: &record,
                                  clock: clock, into: &result.routes[r])
                }
            }
        }

        // Each route's run folder, once everything in it is gone.
        if export {
            progress(.cleaning)
            for (r, route) in routes.enumerated() {
                var made = record.made[route.key] ?? []
                let top = runFolder(run, route.key)
                if made == [top], removeFolderIfEmpty(route, top, run: run, into: &result.routes[r]) { made = [] }
                record.made[route.key] = made.isEmpty ? nil : made
            }
            if record.made.isEmpty { store.clear() } else { try? store.save(record) }
        }
        if Task.isCancelled { result.stopped = true }
        result.seconds = clock() - start
        return result
    }

    // MARK: Reads

    struct Selection: Sendable {
        var stat: [String] = [], heads: [String] = [], parallel: [String] = [], hif: [String] = [], raw: [String] = []
        var all: [String] { stat + heads + parallel + hif + raw }
    }

    /// Hands out photos in a fixed shuffle, each once until they run out.
    struct Picker {
        var all: [String], raws: [String], compressed: [String]
        var next = 0, nextRAW = 0, nextHIF = 0
        var reused = false

        init(all: [String], raws: [String], compressed: [String]) {
            var rng = SeededRandom(seed: 0x5EED_BE7C)
            self.all = all.shuffled(using: &rng)
            self.raws = raws.shuffled(using: &rng)
            self.compressed = compressed.shuffled(using: &rng)
        }

        mutating func take(_ plan: TransferPlan) -> Selection {
            let (all, compressed, raws) = (self.all, self.compressed, self.raws)
            var s = Selection()
            s.stat = take(plan.statCount, from: all, at: \.next)
            s.heads = take(plan.headCount, from: all, at: \.next)
            s.parallel = take(plan.parallelCount, from: all, at: \.next)
            s.hif = take(plan.wholeHIF, from: compressed, at: \.nextHIF)
            s.raw = take(plan.wholeRAW, from: raws, at: \.nextRAW)
            return s
        }

        private mutating func take(_ count: Int, from list: [String], at index: WritableKeyPath<Picker, Int>) -> [String] {
            guard !list.isEmpty else { return [] }
            return (0 ..< count).map { _ in
                if self[keyPath: index] >= list.count { self[keyPath: index] = 0; reused = true }
                defer { self[keyPath: index] += 1 }
                return list[self[keyPath: index]]
            }
        }
    }

    static func measureReads(_ route: any TransferRoute, _ selection: Selection, plan: TransferPlan,
                             clock: @Sendable () -> Double, step: (String) -> Void, into out: inout TransferRouteResult) {
        let folder = route.photoFolder
        let fs = route.photos
        step("list")
        var t = clock()
        do {
            _ = try fs.names(in: folder)
            out.listMs.append(ms(since: t, clock))
        } catch { out.errors.append("list: \(describe(error))") }

        step("stat")
        for name in selection.stat {
            if Task.isCancelled { return }
            t = clock()
            do {
                _ = try fs.fingerprint(of: folder.appending(path: name))
                out.statMs.append(ms(since: t, clock))
            } catch { out.errors.append("stat: \(describe(error))") }
        }

        step("heads")
        for name in selection.heads {
            if Task.isCancelled { return }
            t = clock()
            do {
                _ = try fs.read(folder.appending(path: name), offset: 0, length: plan.headBytes)
                out.headMs.append(ms(since: t, clock))
            } catch { out.errors.append("read: \(describe(error))") }
        }

        step("heads ×\(plan.parallel)")
        if !selection.parallel.isEmpty, !Task.isCancelled {
            let errors = Locked<[String]>([])
            let next = Locked(0)
            t = clock()
            DispatchQueue.concurrentPerform(iterations: max(1, plan.parallel)) { _ in
                while true {
                    let i = next.withValue { value -> Int in defer { value += 1 }; return value }
                    guard i < selection.parallel.count else { return }
                    do {
                        _ = try fs.read(folder.appending(path: selection.parallel[i]), offset: 0, length: plan.headBytes)
                    } catch { errors.withValue { $0.append("read: \(describe(error))") } }
                }
            }
            let batch = ms(since: t, clock)
            out.parallelBatchMs.append(batch)
            if batch > 0 { out.parallelPhotosPerSecond.append(round2(Double(selection.parallel.count) / (batch / 1000))) }
            out.errors += errors.value
        }

        step("whole files")
        for (names, raw) in [(selection.hif, false), (selection.raw, true)] {
            for name in names {
                if Task.isCancelled { return }
                t = clock()
                do {
                    let data = try fs.read(folder.appending(path: name), offset: 0, length: .max)
                    let seconds = clock() - t
                    if seconds > 0, !data.isEmpty {
                        let rate = round2(Double(data.count) / 1e6 / seconds)
                        if raw { out.rawMBps.append(rate) } else { out.hifMBps.append(rate) }
                    }
                } catch { out.errors.append("read: \(describe(error))") }
            }
        }
    }

    /// Listing through every route gives the same photos, and a sample of
    /// sizes match: the routes reach one folder.
    static func sameFolder(_ routes: [any TransferRoute], photos: [String]) -> Bool? {
        guard routes.count > 1 else { return nil }
        let sample = Array(photos.prefix(10))
        var lists: [Set<String>] = [], sizes: [[Int64]] = []
        for route in routes {
            guard let names = try? route.photos.names(in: route.photoFolder) else { return false }
            lists.append(Set(names.filter { !$0.hasPrefix(".") }))
            sizes.append(sample.map { (try? route.photos.fingerprint(of: route.photoFolder.appending(path: $0)).size) ?? -1 })
        }
        return Set(lists).count == 1 && Set(sizes).count == 1 && !(sizes.first?.contains(-1) ?? true)
    }

    // MARK: Export

    /// Typical sizes for the synthetic files: the median HIF/JPG and RAW in
    /// the folder (from a few), or 8 MB and 60 MB.
    static func exportSizes(_ route: any TransferRoute, compressed: [String], raws: [String]) -> (hif: Int, raw: Int) {
        func median(_ names: [String], _ fallback: Int) -> Int {
            let sizes = names.prefix(9).compactMap { try? route.photos.fingerprint(of: route.photoFolder.appending(path: $0)).size }
                .sorted()
            guard !sizes.isEmpty else { return fallback }
            return Int(min(sizes[sizes.count / 2], 200_000_000))
        }
        return (median(compressed, 8_000_000), median(raws, 60_000_000))
    }

    static func measureExport(_ route: any TransferRoute, round: Int, run: String, sizes: (hif: Int, raw: Int), plan: TransferPlan,
                              store: TransferRecordStore, record: inout TransferRecord, clock: @Sendable () -> Double,
                              into out: inout TransferRouteResult) {
        let top = runFolder(run, route.key)
        let roundFolder = "\(top)/round-\(round + 1)"
        let nested = "\(roundFolder)/a/b"
        var made = record.made[route.key] ?? []
        func note(_ path: String) -> Bool {
            made.append(path)
            record.made[route.key] = made
            do { try store.save(record) } catch {
                out.errors.append("record: \(describe(error))")
                return false
            }
            return true
        }
        // The folders: the run's own (first round), the round's, two nested.
        var folders = round == 0 ? [top] : []
        folders += [roundFolder, "\(roundFolder)/a", nested]
        // Recorded before it's made: a create whose reply never came may
        // still have happened (cleaning a folder that isn't there is fine).
        var ready = true
        for folder in folders {
            guard note(folder) else {
                made.removeLast()
                ready = false
                break
            }
            do { try route.makeFolder(folder) } catch {
                out.errors.append("mkdir: \(describe(error))")
                // Already there: not this run's, so never cleaned up by it.
                if (error as? FileSystemError)?.code == EEXIST { made.removeLast() }
                ready = false
                break
            }
        }
        guard ready else {
            out.verified = false
            cleanRound(route, made: &made, keep: top, run: run, clock: clock, into: &out)
            record.made[route.key] = made
            try? store.save(record)
            return
        }

        // The files: random bytes (incompressible) of typical sizes, made
        // before the clock starts. Each is written as export writes, then
        // read back and compared, then let go (only one in memory at once).
        let files = (0 ..< plan.exportHIF).map { ("bench-\($0 + 1).HIF", sizes.hif) }
            + (0 ..< plan.exportRAW).map { ("bench-\($0 + 1).ARW", sizes.raw) }
        let exportRun = ExportName.newRun()
        var total = 0, exportSeconds = 0.0, verified = true, wrote = 0
        for (name, size) in files {
            if Task.isCancelled { break }
            let data = randomData(size)
            let path = "\(nested)/\(name)"
            guard note(path) else { break }
            do {
                let steps = try route.export(data, as: name, in: nested, run: exportRun)
                out.exportWriteMs.append(round2(steps.writeMs))
                out.exportRenameMs.append(round2(steps.renameMs))
                if let sync = steps.syncMs { out.exportSyncMs.append(round2(sync)) }
                total += data.count
                exportSeconds += (steps.writeMs + steps.renameMs) / 1000
                wrote += 1
            } catch {
                out.errors.append("export: \(describe(error))")
                verified = false
                // The name was taken: not this run's file, never removed.
                if (error as? FileSystemError)?.code == EEXIST {
                    made.removeLast()
                    record.made[route.key] = made
                    try? store.save(record)
                }
                continue
            }
            let r = clock()
            do {
                let back = try route.read(scratch: path)
                let s = clock() - r
                if back != data { verified = false }
                if s > 0 { out.readBackMBps.append(round2(Double(back.count) / 1e6 / s)) }
            } catch {
                out.errors.append("read back: \(describe(error))")
                verified = false
            }
        }
        // Write and rename only: not the folder flush (Files only) or
        // opening the folder.
        if exportSeconds > 0, total > 0 { out.exportMBps.append(round2(Double(total) / 1e6 / exportSeconds)) }
        out.verified = (out.verified ?? true) && verified && wrote > 0

        let c = clock()
        cleanRound(route, made: &made, keep: top, run: run, clock: clock, into: &out)
        out.cleanupMs.append(ms(since: c, clock))
        record.made[route.key] = made
        try? store.save(record)
    }

    /// Removes what `made` lists, newest first, except `keep` (the run
    /// folder, removed at the end): files by name (and their export temp
    /// files, which the export made too), folders only once empty. What
    /// couldn't go stays in `made`.
    static func cleanRound(_ route: any TransferRoute, made: inout [String], keep: String, run: String,
                           clock: @Sendable () -> Double, into out: inout TransferRouteResult) {
        var left: [String] = []
        let ours = Set(made)
        for path in made.reversed() {
            if path == keep { left.append(path); continue }
            let (folder, name) = split(path)
            if SidecarName.isTemp(name) {
                // The sidecar save test's temp file: usually never there
                // (each save removes its own), and a server may refuse its
                // name outright. Looked for in a listing; removed only if
                // there.
                do {
                    if try route.names(inScratch: folder).contains(name) { try route.removeFile(path) }
                } catch where isNotFound(error) {
                } catch {
                    out.errors.append("remove: \(describe(error))")
                    left.append(path)
                }
                continue
            }
            if isFile(path) {
                var gone = true
                do {
                    try route.removeFile(path)
                } catch where isNotFound(error) {
                    // Never written (the export failed before its rename).
                } catch {
                    out.errors.append("remove: \(describe(error))")
                    gone = false
                }
                // Kept until its temp file is gone too, to try again later.
                if !removeTemps(route, of: path, into: &out) { gone = false }
                if !gone { left.append(path) }
            } else if !removeFolderIfEmpty(route, path, run: run, ours: ours, into: &out) {
                left.append(path)
            }
        }
        made = left.reversed()
    }

    /// The export temp files of `path`'s file, if a failed export left any:
    /// `.<name>.<8 letters>.photox-part`, in the run's own folder (export
    /// names them itself, so they aren't in the record). False if one is
    /// still there.
    static func removeTemps(_ route: any TransferRoute, of path: String, into out: inout TransferRouteResult) -> Bool {
        let (folder, name) = split(path)
        let names: [String]
        do { names = try route.names(inScratch: folder) } catch {
            return isNotFound(error)
        }
        var ok = true
        for entry in names where ExportName.isTemp(entry) && entry.hasPrefix("." + name + ".") {
            do { try route.removeFile(folder + "/" + entry) } catch {
                out.errors.append("remove temp: \(describe(error))")
                ok = false
            }
        }
        return ok
    }

    /// Removes a folder the run made, only when it's empty (a server may
    /// remove a folder with everything in it: never rely on it refusing).
    /// Anything else in it is left, and reported.
    @discardableResult
    static func removeFolderIfEmpty(_ route: any TransferRoute, _ path: String, run: String, ours: Set<String> = [],
                                    into out: inout TransferRouteResult) -> Bool {
        let names: [String]
        do {
            names = try route.names(inScratch: path)
        } catch where isNotFound(error) {
            return true
        } catch {
            out.errors.append("list: \(describe(error))")
            return false
        }
        guard names.isEmpty else {
            // What the run made and couldn't remove isn't foreign.
            let foreign = names.filter { !ours.contains("\(path)/\($0)") }
            out.foreign += foreign.map { "\(path.split(separator: "/").last ?? "")/\($0)" }
            return false
        }
        do {
            try route.removeFolder(path)
            return true
        } catch {
            out.errors.append("rmdir: \(describe(error))")
            return false
        }
    }

    /// Cleans up after a run that was cut short, from its record: only the
    /// paths it lists, through the route the record names.
    /// The run's folder has to be there: otherwise this is the wrong
    /// folder or share, nothing is touched and the record stays.
    public static func cleanUp(_ record: TransferRecord, route: any TransferRoute, store: TransferRecordStore) -> TransferRouteResult {
        var out = TransferRouteResult(label: route.label)
        var made = record.made[route.key] ?? []
        let top = runFolder(record.run, route.key)
        do {
            _ = try route.names(inScratch: top)
        } catch {
            out.errors.append(isNotFound(error)
                ? "its folder isn’t here: pick the folder that benchmark used (or forget it, if it never got made)"
                : "list: \(describe(error))")
            return out
        }
        cleanRound(route, made: &made, keep: top, run: record.run, clock: { 0 }, into: &out)
        if made == [top] || made.isEmpty {
            if made.isEmpty || removeFolderIfEmpty(route, top, run: record.run, into: &out) { made = [] }
        }
        var next = record
        next.made[route.key] = made.isEmpty ? nil : made
        if next.made.isEmpty { store.clear() } else { try? store.save(next) }
        return out
    }

    /// Forgets a record without removing anything (what's left stays on
    /// the share, for the user to deal with).
    public static func forget(_ store: TransferRecordStore) { store.clear() }

    // MARK: Helpers

    static func isFile(_ path: String) -> Bool {
        let name = split(path).name
        // The sidecar save test's own sidecar temp files too, and its
        // photo whose name starts with "_".
        let plain = name.hasPrefix("_") ? String(name.dropFirst()) : name
        let temp = name.hasPrefix("._") ? "." + name.dropFirst(2) : name
        return (plain.hasPrefix("bench-") || (temp.hasPrefix(".bench-") && SidecarName.isTemp(name))) && name.contains(".")
    }

    static func split(_ path: String) -> (folder: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    static func isNotFound(_ error: any Error) -> Bool {
        (error as? FileSystemError)?.code == ENOENT
    }

    static func describe(_ error: any Error) -> String {
        if let e = error as? FileSystemError { return "\(e.operation.rawValue) \(String(cString: strerror(e.code)))" }
        return String(describing: type(of: error))
    }

    static func ms(since t: Double, _ clock: @Sendable () -> Double) -> Double { round2((clock() - t) * 1000) }
    static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    static func randomData(_ count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress { arc4random_buf(base, buffer.count) }
        }
        return data
    }
}

/// A fixed sequence (SplitMix64), so the photo order is the same each run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value { lock.withLock { _value } }
    func withValue<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&_value) } }
}
