import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar

/// Labs → Direct SMB → Test sidecar saves (TestFlight builds): ratings
/// saved the way the app saves them, by the app's real sidecar writer and
/// write queue (`SidecarWriteQueue`: a queue of its own, with no journal,
/// never the app's), into synthetic sidecars of synthetic photos, through
/// several ways side by side (Files, direct SMB). Like the transfer
/// benchmark it writes only inside its own `photox-bench-<run>-<key>`
/// folder in each way's scratch folder, records every name (the sidecars
/// and their temp files too) before anything is written, and removes
/// exactly what it made.
///
/// What it checks: every save lands (the sidecar holds the last change
/// after the queue is idle); an interrupted save's temp file is found and,
/// discarded, the save goes through; a change made elsewhere (as Lightroom
/// would) is found, and written over only when chosen. Keep saving: one
/// save every 2 seconds for some minutes, to lock the phone, switch apps
/// or walk out of Wi-Fi meanwhile.
/// Also, on its own photo and queue, one save on a name starting with "_"
/// (Sony's Adobe RGB `_DSC…`), whose temp files start with "._": some NAS
/// setups refuse those (Samba's `fruit` veto).
public enum SidecarSaveTest {
    public struct Way: Sendable {
        public var label: String
        /// Makes the run folder and the synthetic photos, and cleans up.
        public var route: any TransferRoute
        /// The sidecar write side the queue writes through.
        public var fs: any SidecarFileSystem
        /// The URL `fs` knows a scratch path by.
        public var url: @Sendable (String) -> URL
        /// Folder access and background time for the queue.
        public var host: any SidecarQueueHost

        public init(label: String, route: any TransferRoute, fs: any SidecarFileSystem,
                    url: @escaping @Sendable (String) -> URL, host: any SidecarQueueHost) {
            self.label = label
            self.route = route
            self.fs = fs
            self.url = url
            self.host = host
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var label: String
        /// Each save: from queued to confirmed on disk (read back), in ms.
        public var settleMs: [Double] = []
        /// Saves confirmed, of those asked.
        public var saved = 0
        public var asked = 0
        /// Its folder and photos were made: it ran.
        public var setUp = false
        /// Saves the queue gave up on (after its own retries), and why.
        public var failures = 0
        /// Keep saving: an interrupted save's temp file was in the way (a
        /// save cut short by a dropped connection), and was discarded.
        public var leftovers = 0
        /// Keep saving: photos whose changes still weren't on disk at the
        /// end, after the last retries.
        public var unsettled = 0
        /// Times Retry was needed (keep saving: as the app retries when it
        /// comes back to the foreground).
        public var retries = 0
        /// Sidecars that didn't hold the last change at the end.
        public var wrongOnDisk = 0
        /// An interrupted save's temp file was found, discarded, and the
        /// save then went through (nil: not checked).
        public var leftoverHandled: Bool?
        /// A change made elsewhere was found, and written over when chosen.
        public var conflictHandled: Bool?
        /// One save on a photo whose name starts with "_" (Sony names Adobe
        /// RGB files `_DSC1234`): "saved", or why not. Its temp files start
        /// with "._", which Samba's default `fruit` setup refuses. Reported
        /// on its own, not part of passing. Nil: not checked.
        public var underscore: String?
        public var errors: [String] = []
        public var id: String { label }
    }

    public struct Result: Sendable, Equatable {
        public var date = Date()
        public var photos = 0
        public var rounds = 0
        /// Keep saving: for how long, in minutes; nil for the comparison.
        public var minutes: Double?
        public var rows: [Row] = []
        public var leftBehind: [String] = []
        public var foreign: [String] = []
        public var errors: [String] = []
        public var refused: String?
        public var stopped = false

        /// Every way ran, every change ended up on disk, and (the
        /// comparison, run to the end) every save landed first time and both
        /// checks passed. Keep saving tolerates saves that needed a retry or
        /// left a temp file behind (what it's there to provoke): only what's
        /// on disk at the end counts, and those are shown as numbers.
        public var passed: Bool {
            refused == nil && !rows.isEmpty && rows.allSatisfy { row in
                guard row.setUp, row.asked > 0, row.wrongOnDisk == 0, row.unsettled == 0 else { return false }
                if minutes != nil { return true }
                guard row.saved == row.asked else { return false }
                if stopped { return true }
                return row.leftoverHandled == true && (photos < 2 || row.conflictHandled == true)
            }
        }
    }

    public enum Phase: Sendable, Equatable {
        case preparing
        case saving(Int, of: Int, way: String)
        case checking
        case cleaning
    }

    /// One way, set up: its folder, photos, sidecars and queue.
    private struct Ready {
        var top: String
        var folder: URL
        var volume: VolumeIdentity
        var locations: [SidecarLocation]
        var photos: [FileFingerprint]
        var queue: SidecarWriteQueue
        /// What each sidecar should hold once the queue is idle.
        var intended: [SidecarFields]
    }

    /// Size of each synthetic photo (a HIF/JPG's first bytes are all the
    /// writer looks at: its size and time).
    static let photoSize = 64 * 1024
    static let labels = ["Red", "Yellow", "Green", "Blue", "Purple"]

    /// The change saved for photo `p` in cycle `c` (each cycle saves every
    /// photo once): always different from the same photo's change in the
    /// cycle before, so every save writes.
    static func intent(cycle c: Int, photo p: Int) -> SidecarIntent {
        SidecarIntent(rating: .some(String((c + p) % 5 + 1)), label: .some(labels[(2 * c + p) % labels.count]))
    }

    /// The comparison (`minutes` nil: `rounds` saves of every photo, every
    /// way taking turns, then the interrupted-save and changed-elsewhere
    /// checks), or keep saving for `minutes`. Call off the main thread.
    public static func run(_ ways: [Way], photos: Int = 5, rounds: Int = 6, minutes: Double? = nil,
                           store: TransferRecordStore, scratchNames: [String: String] = [:],
                           clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                           cancelled: @escaping @Sendable () -> Bool = { Task.isCancelled },
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async -> Result {
        var result = Result(photos: photos, rounds: minutes == nil ? rounds : 0, minutes: minutes,
                            rows: ways.map { Row(label: $0.label) })
        guard !ways.isEmpty, photos > 0 else { return result }
        guard store.load() == nil else {
            result.refused = "an earlier benchmark didn't finish cleaning up: clean it up first"
            return result
        }
        progress(.preparing)
        let run = TransferBenchmark.newRun()
        var record = TransferRecord(run: run, started: Date())
        record.scratchNames = scratchNames

        func note(_ path: String, _ key: String) -> Bool {
            record.made[key, default: []].append(path)
            do { try store.save(record) } catch { return false }
            return true
        }
        func forget(_ path: String, _ key: String) {
            record.made[key]?.removeAll { $0 == path }
            if record.made[key]?.isEmpty == true { record.made[key] = nil }
            if record.made.isEmpty { store.clear() } else { try? store.save(record) }
        }

        // Set up each way: its run folder, the photos, the sidecars' names.
        var ready: [Ready?] = []
        for (i, way) in ways.enumerated() {
            let key = way.route.key
            let top = TransferBenchmark.runFolder(run, key)
            guard note(top, key) else {
                result.rows[i].errors.append("record")
                ready.append(nil)
                continue
            }
            do {
                try await io { try way.route.makeFolder(top) }
            } catch {
                result.rows[i].errors.append("mkdir: \(TransferBenchmark.describe(error))")
                if (error as? FileSystemError)?.code == EEXIST { forget(top, key) }
                ready.append(nil)
                continue
            }
            // Every name it may make, recorded before the first is written:
            // a save cut short by a dropped connection can leave its temp.
            var recorded = true
            for p in 1 ... photos {
                for name in ["bench-\(p).HIF", "bench-\(p).xmp", SidecarName.temp(for: "bench-\(p).xmp")] where recorded {
                    recorded = note("\(top)/\(name)", key)
                }
            }
            guard recorded else {
                result.rows[i].errors.append("record")
                ready.append(nil)
                continue
            }
            let folder = way.url(top)
            var made: [FileFingerprint] = []
            for p in 1 ... photos {
                do {
                    let name = "bench-\(p).HIF"
                    _ = try await io { try way.route.export(TransferBenchmark.randomData(photoSize), as: name, in: top,
                                                            run: ExportName.newRun()) }
                    made.append(try await io { try way.fs.fingerprint(of: folder.appending(path: name)) })
                } catch {
                    result.rows[i].errors.append("photo: \(TransferBenchmark.describe(error))")
                    break
                }
            }
            let volume = try? await io { try way.fs.volumeIdentity(of: folder) }
            guard made.count == photos, let volume = volume.flatMap({ $0 }) else {
                if made.count == photos { result.rows[i].errors.append("the scratch folder's volume can't be told") }
                ready.append(nil)
                continue
            }
            result.rows[i].setUp = true
            let locations = (1 ... photos).map { SidecarLocation(folder: folder, volume: volume, stem: "bench-\($0)") }
            ready.append(Ready(top: top, folder: folder, volume: volume, locations: locations, photos: made,
                               queue: SidecarWriteQueue(fs: way.fs, host: way.host), intended: Array(repeating: .empty, count: photos)))
        }

        /// One save through way `i`'s queue: queued, waited for, checked.
        func save(_ i: Int, photo p: Int, _ intent: SidecarIntent) async {
            guard var way = ready[i] else { return }
            result.rows[i].asked += 1
            let start = clock()
            do {
                try await way.queue.enqueue(intent, at: way.locations[p], shownOnDisk: way.intended[p], mainFile: .file(way.photos[p]))
            } catch {
                result.rows[i].errors.append("queue: \(error)")
                return
            }
            way.intended[p] = intent.applied(to: way.intended[p])
            ready[i] = way
            await way.queue.idle()
            let waiting = await Self.blocked(way, photo: p)
            if waiting.isEmpty {
                result.rows[i].saved += 1
                result.rows[i].settleMs.append(TransferBenchmark.round2((clock() - start) * 1000))
            } else {
                result.rows[i].failures += 1
                for event in waiting { result.rows[i].errors.append("save: \(describe(event.status))") }
            }
        }

        /// Keep saving: what waits is settled as the app's user would. A
        /// failed save is retried (as the app does back in the foreground);
        /// an interrupted save's temp file (a save cut short) is discarded.
        func unblock(_ i: Int) async {
            guard let way = ready[i] else { return }
            var retry = false
            for event in await way.queue.snapshot(in: way.folder, on: way.volume) {
                switch event.status {
                case .leftover:
                    result.rows[i].leftovers += 1
                    _ = await way.queue.resolve(event.location, .discardLeftover)
                case .failed, .slow:
                    retry = true
                case .changedElsewhere:
                    result.rows[i].errors.append("save: \(describe(event.status))")
                case .pending, .written:
                    break
                }
            }
            if retry {
                result.rows[i].retries += 1
                await way.queue.retryWaiting()
            }
        }

        /// One save on its own `_bench-u` photo, through a queue of its own,
        /// so a refusal there leaves the rest of the run alone.
        func checkUnderscore(_ i: Int) async -> String? {
            guard let way = ready[i] else { return nil }
            let key = ways[i].route.key, route = ways[i].route, fs = ways[i].fs, stem = "_bench-u"
            for name in ["\(stem).HIF", "\(stem).xmp", SidecarName.temp(for: "\(stem).xmp")] {
                guard note("\(way.top)/\(name)", key) else { return "not checked: its names couldn't be recorded" }
            }
            let photoURL = way.folder.appending(path: "\(stem).HIF")
            let photo: FileFingerprint
            do {
                _ = try await io { try route.export(TransferBenchmark.randomData(photoSize), as: "\(stem).HIF", in: way.top,
                                                    run: ExportName.newRun()) }
                photo = try await io { try fs.fingerprint(of: photoURL) }
            } catch {
                // Copying it in uses a temp name starting with "._" too.
                return "NO: its photo couldn't be copied in (\(TransferBenchmark.describe(error)))"
            }
            // One attempt answers the question (no retries to wait out).
            let queue = SidecarWriteQueue(fs: fs, host: ways[i].host, retryDelays: [])
            let location = SidecarLocation(folder: way.folder, volume: way.volume, stem: stem)
            do {
                try await queue.enqueue(SidecarIntent(rating: .some("3")), at: location, shownOnDisk: .empty, mainFile: .file(photo))
            } catch {
                return "NO: \(TransferBenchmark.describe(error))"
            }
            await queue.idle()
            if let event = await queue.snapshot(in: way.folder, on: way.volume).first {
                return "NO: \(describe(event.status))"
            }
            return "saved"
        }
        for i in ways.indices where ready[i] != nil && !cancelled() {
            result.rows[i].underscore = await checkUnderscore(i)
        }

        let total = minutes.map { Int($0 * 30) } ?? rounds * photos
        if let minutes {
            // Keep saving: every 2 s a change for the next photo, every way.
            let end = clock() + minutes * 60
            var n = 0
            while clock() < end, !cancelled() {
                let p = n % photos
                let intent = Self.intent(cycle: n / photos, photo: p)
                for i in ways.indices {
                    progress(.saving(n + 1, of: total, way: ways[i].label))
                    await unblock(i)
                    await save(i, photo: p, intent)
                }
                n += 1
                try? await Task.sleep(for: .seconds(2))
            }
            result.stopped = cancelled()
            // Anything still waiting gets settled before the check.
            for i in ways.indices {
                guard let way = ready[i] else { continue }
                for _ in 0 ..< 3 where !(await way.queue.snapshot(in: way.folder, on: way.volume)).isEmpty {
                    await unblock(i)
                    await way.queue.idle()
                }
                result.rows[i].unsettled = await way.queue.snapshot(in: way.folder, on: way.volume).count
            }
        } else {
            var n = 0
            rounds: for round in 0 ..< rounds {
                for p in 0 ..< photos {
                    let intent = Self.intent(cycle: round, photo: p)
                    var order = (0 ..< ways.count).map { (n + $0) % ways.count }
                    if round % 2 == 1 { order.reverse() }
                    for i in order {
                        if cancelled() { result.stopped = true; break rounds }
                        progress(.saving(n + 1, of: total, way: ways[i].label))
                        await save(i, photo: p, intent)
                    }
                    n += 1
                }
            }
            if !result.stopped {
                progress(.checking)
                for i in ways.indices where ready[i] != nil {
                    result.rows[i].leftoverHandled = await checkLeftover(ways[i], &ready[i]!, into: &result.rows[i])
                    if photos > 1 {
                        result.rows[i].conflictHandled = await checkConflict(ways[i], &ready[i]!, into: &result.rows[i])
                    }
                }
            }
        }

        // Every sidecar holds the last change; no temp file is left.
        progress(.checking)
        for i in ways.indices {
            guard let way = ready[i] else { continue }
            for p in 0 ..< photos {
                let location = way.locations[p]
                let fs = ways[i].fs
                do {
                    let onDisk = try await io { try SidecarWriter.fields(at: location, using: fs) }
                    let leftover = try await io { try SidecarWriter.leftover(at: location, using: fs) }
                    if onDisk != way.intended[p] || leftover != nil { result.rows[i].wrongOnDisk += 1 }
                } catch {
                    result.rows[i].wrongOnDisk += 1
                    result.rows[i].errors.append("check: \(error)")
                }
            }
        }

        // Clean up: files (and their export temps), then the folders.
        progress(.cleaning)
        var failure = TransferRouteResult(label: "")
        for (key, paths) in record.made {
            guard let route = ways.first(where: { $0.route.key == key })?.route else { continue }
            let ours = Set(paths)
            for path in paths.reversed() {
                let (folder, name) = TransferBenchmark.split(path)
                if SidecarName.isTemp(name) {
                    // A sidecar's temp file is usually not there (each save
                    // removes its own): looked for in a listing, removed only
                    // if there.
                    do {
                        let names = try await io { try route.names(inScratch: folder) }
                        if names.contains(name) { try await io { try route.removeFile(path) } }
                        forget(path, key)
                    } catch where TransferBenchmark.isNotFound(error) {
                        forget(path, key)
                    } catch {
                        failure.errors.append("remove: \(TransferBenchmark.describe(error))")
                    }
                } else if TransferBenchmark.isFile(path) {
                    let temps = await blocking { () -> (Bool, [String]) in
                        var out = TransferRouteResult(label: "")
                        let ok = TransferBenchmark.removeTemps(route, of: path, into: &out)
                        return (ok, out.errors)
                    }
                    failure.errors += temps.1
                    do {
                        try await io { try route.removeFile(path) }
                        if temps.0 { forget(path, key) }
                    } catch where TransferBenchmark.isNotFound(error) {
                        if temps.0 { forget(path, key) }
                    } catch {
                        failure.errors.append("remove: \(TransferBenchmark.describe(error))")
                    }
                } else {
                    let removed = await blocking { () -> (Bool, TransferRouteResult) in
                        var out = TransferRouteResult(label: "")
                        let ok = TransferBenchmark.removeFolderIfEmpty(route, path, run: run, ours: ours, into: &out)
                        return (ok, out)
                    }
                    failure.errors += removed.1.errors
                    failure.foreign += removed.1.foreign
                    if removed.0 { forget(path, key) }
                }
            }
        }
        result.leftBehind = record.made.values.flatMap { $0 }
        result.foreign = failure.foreign
        result.errors = failure.errors
        return result
    }

    /// An interrupted save's temp file (made here, as a save cut short
    /// would leave it) holds the next save back; discarded, the save goes
    /// through and the temp file is gone.
    private static func checkLeftover(_ way: Way, _ ready: inout Ready, into row: inout Row) async -> Bool {
        let location = ready.locations[0], fs = way.fs
        do {
            try await io {
                try fs.withFolder(location.folder, on: location.volume) { folder in
                    _ = try folder.createNew(location.tempName, contents: Data("an interrupted save".utf8))
                }
            }
            let intent = SidecarIntent(rating: .some(otherRating(than: ready.intended[0].rating)))
            try await ready.queue.enqueue(intent, at: location, shownOnDisk: ready.intended[0], mainFile: .file(ready.photos[0]))
            ready.intended[0] = intent.applied(to: ready.intended[0])
            await ready.queue.idle()
            guard case .leftover = await blocked(ready, photo: 0).first?.status else {
                row.errors.append("interrupted save: its temp file wasn't noticed")
                return false
            }
            _ = await ready.queue.resolve(location, .discardLeftover)
            await ready.queue.idle()
            let waiting = await blocked(ready, photo: 0)
            let leftover = try await io { try SidecarWriter.leftover(at: location, using: fs) }
            guard waiting.isEmpty, leftover == nil else {
                row.errors.append("interrupted save: not settled after Discard")
                return false
            }
            return true
        } catch {
            row.errors.append("interrupted save: \(error)")
            return false
        }
    }

    /// Another app changes a sidecar (written directly, not through the
    /// queue): the next save finds it and waits; Write Mine then puts the
    /// change over it.
    private static func checkConflict(_ way: Way, _ ready: inout Ready, into row: inout Row) async -> Bool {
        let location = ready.locations[1], fs = way.fs
        do {
            let current = ready.intended[1]
            let elsewhere = SidecarIntent(label: .some(labels.first { $0 != current.label } ?? "Purple"))
            let written = try await io { try SidecarWriter.write(elsewhere, expected: current, at: location, using: fs) }
            guard case .written(let onDisk, _) = written else {
                row.errors.append("changed elsewhere: the other app's change wasn't written (\(written))")
                return false
            }
            let mine = SidecarIntent(rating: .some(otherRating(than: onDisk.rating)))
            try await ready.queue.enqueue(mine, at: location, shownOnDisk: current, mainFile: .file(ready.photos[1]))
            await ready.queue.idle()
            guard case .changedElsewhere(let found, _) = await blocked(ready, photo: 1).first?.status,
                  found == onDisk else {
                row.errors.append("changed elsewhere: not noticed")
                ready.intended[1] = mine.applied(to: onDisk)
                return false
            }
            _ = await ready.queue.resolve(location, .writeMine(onDisk: found))
            await ready.queue.idle()
            ready.intended[1] = mine.applied(to: found)
            guard (await blocked(ready, photo: 1)).isEmpty else {
                row.errors.append("changed elsewhere: not settled after Write Mine")
                return false
            }
            return true
        } catch {
            row.errors.append("changed elsewhere: \(error)")
            return false
        }
    }

    /// What waits for photo `p` (not the folder's other photos).
    private static func blocked(_ ready: Ready, photo p: Int) async -> [SidecarWriteQueue.Event] {
        await ready.queue.snapshot(in: ready.folder, on: ready.volume).filter { $0.location == ready.locations[p] }
    }

    /// A star rating other than `rating`.
    static func otherRating(than rating: String?) -> String {
        ["2", "4", "1", "3", "5"].first { $0 != rating } ?? "2"
    }

    static func describe(_ status: SidecarWriteQueue.Status) -> String {
        switch status {
        case .pending: "still pending"
        case .written: "written"
        case .failed(let error, _): "failed: \(error)"
        case .changedElsewhere: "changed elsewhere"
        case .leftover: "an earlier save's temp file is in the way"
        case .slow(_, let running): running ? "slow, still running" : "hung, waiting to retry"
        }
    }

    /// Blocking file work off Swift's shared pool.
    private static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await BlockingIO.run { Swift.Result { try body() } }.get()
    }

    private static func blocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await BlockingIO.run(body)
    }

    // MARK: Report

    /// Middle (90th percentile, slowest) of the save times, in ms.
    static func summary(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "–" }
        let sorted = values.sorted()
        let middle = sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        let p90 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.9).rounded(.up)) - 1)]
        return "\(Int(middle.rounded())) (\(Int(p90.rounded())), \(Int(sorted.last!.rounded())))"
    }

    public static func text(_ result: Result, header: [(String, String)]) -> String {
        var lines = [
            (result.minutes.map { "Sidecar saves, kept up for \($0.formatted()) min" } ?? "Sidecar saves · \(result.rounds) rounds × \(result.photos) photos")
                + " · \(result.date.formatted(date: .abbreviated, time: .shortened))",
        ]
        for (key, value) in header { lines.append("\(key): \(value)") }
        if let refused = result.refused { lines.append("Not run: \(refused)") }
        if result.stopped { lines.append("Stopped before the end.") }
        lines.append(result.passed ? "Result: every save landed; every check passed." : "Result: NOT every save landed or check passed (see below).")
        if !result.leftBehind.isEmpty {
            lines.append("Couldn't remove \(result.leftBehind.count) item(s) it made: clean up from Unfinished")
        }
        if !result.foreign.isEmpty { lines.append("Found \(result.foreign.count) item(s) in its folders it didn't make: left alone") }
        for error in Array(Set(result.errors)).sorted().prefix(3) { lines.append("Clean-up: " + error) }
        lines.append("")
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }
        let checks = result.minutes == nil
        lines.append(pad("Way", 12) + pad("Save ms: middle (90%, slowest)", 32) + pad("Saved", 9) + pad("Retries", 9)
            + pad("Wrong", 7) + (checks ? pad("Interrupted", 13) + "Elsewhere" : pad("Cut short", 11) + "Unsettled"))
        func check(_ value: Bool?) -> String { value.map { $0 ? "handled" : "NO" } ?? "–" }
        for row in result.rows {
            lines.append(pad(row.label, 12) + pad(summary(row.settleMs), 32) + pad("\(row.saved)/\(row.asked)", 9)
                + pad("\(row.retries)", 9) + pad("\(row.wrongOnDisk)", 7)
                + (checks ? pad(check(row.leftoverHandled), 13) + check(row.conflictHandled)
                          : pad("\(row.leftovers)", 11) + "\(row.unsettled)"))
            if !row.setUp { lines.append("    didn't run: its folder or photos couldn't be made") }
            if let underscore = row.underscore { lines.append("    a name starting with _ (_bench-u): " + underscore) }
            for error in Array(Set(row.errors)).sorted().prefix(3) { lines.append("    " + error) }
        }
        lines.append("")
        lines.append("Saved as the app saves a rating: the real write queue and writer (temp file written and flushed,")
        lines.append("renamed over the sidecar, read back) into synthetic sidecars of synthetic photos in the scratch")
        lines.append("folder, each way taking turns; removed after. Save time: queued to confirmed on disk. Wrong:")
        lines.append("sidecars not holding the last change at the end. Saved counts saves that landed first time;")
        lines.append("Retries, the times a failed save was retried.")
        if checks {
            lines.append("Interrupted: an earlier save's temp file is found and, discarded, the save goes through.")
            lines.append("Elsewhere: a change by another app is found and written over only when chosen.")
        } else {
            lines.append("Cut short, saves whose temp file was left (discarded, then saved); Unsettled, photos still")
            lines.append("waiting at the end. It passes when every change is on disk at the end.")
        }
        lines.append("A name starting with _: Sony names Adobe RGB photos _DSC…; their temp files start with \"._\",")
        lines.append("which some NAS setups refuse. Checked on its own photo, not part of the result.")
        return lines.joined(separator: "\n")
    }
}
