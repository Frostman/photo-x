import Foundation
import PhotoXFiles

/// Labs → Direct SMB → Compare write settings: the same synthetic files
/// written the way Export writes (temp file, flushed, renamed) through
/// several ways, side by side, read back and compared, removed straight
/// after. Like the transfer benchmark's export, it writes only inside its
/// own `photox-bench-<run>-<key>` folder in each route's scratch folder,
/// recording every path before making it, and removes exactly what it made.
public enum WriteSweep {
    /// One way to write: a label, and the route that writes that way.
    /// Ways may share a route key (several direct settings): each gets a
    /// folder of its own inside the key's run folder.
    public struct Way: Sendable {
        public var label: String
        public var route: any TransferRoute
        public init(label: String, route: any TransferRoute) {
            self.label = label
            self.route = route
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var label: String
        /// MB/s per round: bytes over write-and-rename time.
        public var writeMBps: [Double] = []
        /// Every file read back the same.
        public var sameBytes = true
        public var errors: [String] = []
        public var id: String { label }
    }

    public struct Result: Sendable, Equatable {
        public var date = Date()
        public var rounds = 0
        public var rows: [Row] = []
        /// Sizes written each round, each way.
        public var fileSizes: [Int] = []
        /// What it made and couldn't remove (still recorded: Unfinished
        /// cleans it up).
        public var leftBehind: [String] = []
        /// What else was found in its folders (left alone; not ours).
        public var foreign: [String] = []
        /// Clean-up failures.
        public var errors: [String] = []
        /// Why it didn't run at all.
        public var refused: String?
        public var stopped = false
    }

    public enum Phase: Sendable, Equatable {
        case preparing
        case round(Int, of: Int, file: Int, files: Int, way: String)
        case cleaning
    }

    /// Writes `fileSizes` (random bytes) every way, each file every way back
    /// to back before the next, the order turning from file to file and
    /// reversed every other round. Each is read back and compared (not
    /// timed), then removed. `scratchNames`: as the transfer benchmark's
    /// record keeps them, for cleaning up after a cut-short run. Blocking:
    /// call off the main thread.
    public static func run(_ ways: [Way], fileSizes: [Int], rounds: Int, store: TransferRecordStore,
                           scratchNames: [String: String] = [:],
                           clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                           cancelled: @Sendable () -> Bool = { Task.isCancelled },
                           progress: @Sendable (Phase) -> Void = { _ in }) -> Result {
        var result = Result(rounds: rounds, rows: ways.map { Row(label: $0.label) }, fileSizes: fileSizes)
        guard !ways.isEmpty, !fileSizes.isEmpty else { return result }
        // An earlier run's record means its leftovers aren't cleaned up yet:
        // never write over that record.
        guard store.load() == nil else {
            result.refused = "an earlier benchmark didn't finish cleaning up: clean it up first"
            return result
        }
        progress(.preparing)
        let run = TransferBenchmark.newRun()
        var record = TransferRecord(run: run, started: Date())
        record.scratchNames = scratchNames
        var failure = TransferRouteResult(label: "")

        /// Records `path` for its route before it's made.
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

        // Each key's run folder, then a folder per way inside it.
        var folders: [String?] = []
        var made: Set<String> = []
        for (i, way) in ways.enumerated() {
            let key = way.route.key
            let top = TransferBenchmark.runFolder(run, key)
            if !made.contains(top) {
                guard note(top, key) else {
                    result.rows[i].errors.append("record")
                    folders.append(nil)
                    continue
                }
                do {
                    try way.route.makeFolder(top)
                    made.insert(top)
                } catch {
                    result.rows[i].errors.append("mkdir: \(TransferBenchmark.describe(error))")
                    if (error as? FileSystemError)?.code == EEXIST { forget(top, key) }
                }
            }
            guard made.contains(top) else { folders.append(nil); continue }
            let folder = "\(top)/w\(i + 1)"
            guard note(folder, key) else { folders.append(nil); continue }
            do {
                try way.route.makeFolder(folder)
                folders.append(folder)
            } catch {
                result.rows[i].errors.append("mkdir: \(TransferBenchmark.describe(error))")
                if (error as? FileSystemError)?.code == EEXIST { forget(folder, key) }
                folders.append(nil)
            }
        }

        rounds: for round in 0 ..< rounds {
            var bytes = Array(repeating: 0, count: ways.count), seconds = Array(repeating: 0.0, count: ways.count)
            for (f, size) in fileSizes.enumerated() {
                let data = TransferBenchmark.randomData(size)
                var order = (0 ..< ways.count).map { (f + round + $0) % ways.count }
                if round % 2 == 1 { order.reverse() }
                for i in order {
                    if cancelled() { result.stopped = true; break rounds }
                    guard let folder = folders[i] else { continue }
                    let way = ways[i], key = way.route.key
                    progress(.round(round + 1, of: rounds, file: f + 1, files: fileSizes.count, way: way.label))
                    let name = "bench-\(round + 1)-\(f + 1).bin"
                    let path = "\(folder)/\(name)"
                    guard note(path, key) else { result.rows[i].errors.append("record"); continue }
                    do {
                        let steps = try way.route.export(data, as: name, in: folder, run: ExportName.newRun())
                        bytes[i] += data.count
                        seconds[i] += (steps.writeMs + steps.renameMs) / 1000
                    } catch {
                        result.rows[i].errors.append("write: \(TransferBenchmark.describe(error))")
                        result.rows[i].sameBytes = false
                        // The name was taken: not this run's, never removed.
                        if (error as? FileSystemError)?.code == EEXIST { forget(path, key) }
                        continue
                    }
                    do {
                        if try way.route.read(scratch: path) != data { result.rows[i].sameBytes = false }
                    } catch {
                        result.rows[i].errors.append("read back: \(TransferBenchmark.describe(error))")
                        result.rows[i].sameBytes = false
                    }
                    do {
                        try way.route.removeFile(path)
                        forget(path, key)
                    } catch {
                        result.rows[i].errors.append("remove: \(TransferBenchmark.describe(error))")
                    }
                }
            }
            for i in ways.indices where seconds[i] > 0 {
                result.rows[i].writeMBps.append(TransferBenchmark.round2(Double(bytes[i]) / 1e6 / seconds[i]))
            }
        }

        // What's left: files that couldn't go (and their temps), then the
        // folders, newest first, each only once empty.
        progress(.cleaning)
        for (key, paths) in record.made {
            guard let route = ways.first(where: { $0.route.key == key })?.route else { continue }
            let ours = Set(paths)
            for path in paths.reversed() {
                if TransferBenchmark.isFile(path) {
                    // Forgotten only once its export temp is gone too.
                    let temps = TransferBenchmark.removeTemps(route, of: path, into: &failure)
                    do {
                        try route.removeFile(path)
                        if temps { forget(path, key) }
                    } catch where TransferBenchmark.isNotFound(error) {
                        if temps { forget(path, key) }
                    } catch {
                        failure.errors.append("remove: \(TransferBenchmark.describe(error))")
                    }
                } else if TransferBenchmark.removeFolderIfEmpty(route, path, run: run, ours: ours, into: &failure) {
                    forget(path, key)
                }
            }
        }
        result.leftBehind = record.made.values.flatMap { $0 }
        result.foreign = failure.foreign
        result.errors = failure.errors
        return result
    }

    /// The result as text to read and share.
    public static func text(_ result: Result, header: [(String, String)], notes: [(String, String)] = []) -> String {
        let mb = { (n: Int) in String(format: "%.0f", Double(n) / 1e6) }
        var lines = ["Write settings · \(result.rounds) rounds · \(result.date.formatted(date: .abbreviated, time: .shortened))"]
        for (key, value) in header { lines.append("\(key): \(value)") }
        lines.append("Files written: " + result.fileSizes.map { "\(mb($0)) MB" }.joined(separator: ", ")
            + " each round, each way, as Export writes (temp, flushed, renamed); read back, removed")
        for (key, value) in notes { lines.append("\(key): \(value)") }
        if let refused = result.refused { lines.append("Not run: \(refused)") }
        if result.stopped { lines.append("Stopped before the end.") }
        if !result.leftBehind.isEmpty {
            lines.append("Couldn't remove \(result.leftBehind.count) item(s) it made: clean up from Unfinished")
        }
        if !result.foreign.isEmpty {
            lines.append("Found \(result.foreign.count) item(s) in its folders it didn't make: left alone")
        }
        for error in Array(Set(result.errors)).sorted().prefix(3) { lines.append("Clean-up: " + error) }
        lines.append("")
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }
        lines.append(pad("Way", 30) + pad("Write (MB/s)", 22) + "Same bytes")
        for row in result.rows {
            // A way whose bytes didn't come back the same has no speed.
            lines.append(pad(row.label, 30) + pad(row.sameBytes ? summary(row.writeMBps) : "–", 22) + (row.sameBytes ? "yes" : "NO"))
            for error in Array(Set(row.errors)).sorted().prefix(2) { lines.append("    " + error) }
        }
        lines.append("")
        lines.append("Middle value (fastest–slowest) over the rounds: bytes over write and rename time. Side by side:")
        lines.append("each file is written every way back to back before the next, the order turning from file to")
        lines.append("file and reversed every other round. Sized first: the file is made at its full size, then")
        lines.append("written in pieces; grown: the pieces extend it.")
        return lines.joined(separator: "\n")
    }

    static func summary(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "–" }
        let sorted = values.sorted(), half = sorted.count / 2
        let middle = sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
        let f = { (v: Double) in v >= 100 ? String(Int(v.rounded())) : String(format: "%.1f", v) }
        return sorted.count == 1 ? f(middle) : "\(f(middle)) (\(f(sorted.last!))–\(f(sorted.first!)))"
    }
}
