import Foundation
import PhotoXFiles
import PhotoXLabs
import PhotoXModel
import PhotoXSMB

/// Labs → Direct SMB → Compare read settings: the same whole RAW and
/// HIF/JPG files read with each read plan (and through Files, when that
/// folder is picked), taking turns, to find the fastest way to read a whole
/// photo over direct SMB. Reads only.
struct ReadSweep: Sendable, Equatable {
    struct Row: Sendable, Equatable, Identifiable {
        var label: String
        /// MB/s, one per round.
        var raw: [Double] = []
        var compressed: [Double] = []
        var id: String { label }
    }

    var date = Date()
    var rounds = 0
    var rows: [Row] = []
    var notes: [(String, String)] = []
    var error: String?
    var stopped = false

    static func == (a: ReadSweep, b: ReadSweep) -> Bool {
        a.date == b.date && a.rows == b.rows && a.error == b.error && a.stopped == b.stopped
    }

    /// The plans compared (and offered by the Whole files setting): one
    /// request at a time, then pieces in flight × piece size, up to 16 at
    /// once. Pieces fitted to each file (`SMBReadPlan.fit`) measured slower
    /// than fixed ones (v0.700.0), so they're not among them.
    static let plans: [SMBReadPlan] = [
        .oneAtATime,
        SMBReadPlan(pieces: 4, pieceSize: 2 << 20),
        SMBReadPlan(pieces: 8, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 8, pieceSize: 512 << 10),
        SMBReadPlan(pieces: 12, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 12, pieceSize: 512 << 10),
        SMBReadPlan(pieces: 16, pieceSize: 1 << 20),
        SMBReadPlan(pieces: 16, pieceSize: 512 << 10),
        SMBReadPlan(pieces: 16, pieceSize: 256 << 10),
    ]

    enum Phase: Sendable {
        case warming(Int, Int)
        case round(Int, Int, String)
    }

    /// Up to `rawCount` RAWs and `compressedCount` HIF/JPGs from `folder`
    /// (a path in the share), read whole once to warm the server's cache,
    /// then `rounds` rounds. In a round each photo is read with every plan
    /// and through Files (`filesFolder`, the same folder, when given), back
    /// to back, before the next photo. Off the main thread; stops between
    /// reads when `cancelled`.
    static func run(pool: SMBPool, folder: String, filesFolder: URL?, plans: [SMBReadPlan] = plans, rounds: Int = 4,
                    rawCount: Int = 3, compressedCount: Int = 5,
                    isNetworkShare: @Sendable (URL) -> Bool = { _ in true },
                    cancelled: @Sendable () -> Bool = { Task.isCancelled },
                    progress: @Sendable (Phase) -> Void = { _ in }) -> ReadSweep {
        var sweep = ReadSweep(rounds: rounds)
        let prefix = folder.isEmpty ? "" : folder + "/"
        // Every connection made first, so no timed read pays for a connect:
        // what they cost in memory, and how many the server took.
        let before = Benchmark.memory()
        pool.connectAll()
        let after = Benchmark.memory()
        let connected = pool.connections.count { $0.info != nil }
        var connectionNotes = [("Connections", "\(connected) of \(pool.connections.count) made")]
        if let before, let after {
            connectionNotes.append(("App memory", "\(Int(before.inUse)) MB before connecting, \(Int(after.inUse)) MB with "
                + "\(connected) connections (" + Self.change(after.inUse - before.inUse) + ")"))
        }
        let entries: [SMBEntry]
        do {
            entries = try pool.use { try $0.list(folder) }
        } catch {
            sweep.error = "couldn’t list the folder: \(DirectSMBModel.smb(error).description)"
            return sweep
        }
        let photos = entries.filter { !$0.isDirectory && DirectSMBModel.isPhoto($0.name) }.sorted { $0.name < $1.name }
        let raws = Array(photos.filter { PhotoFile.Role(fileName: $0.name) == .raw }.prefix(rawCount))
        let compressed = Array(photos.filter { PhotoFile.Role(fileName: $0.name) == .compressed }.prefix(compressedCount))
        guard !raws.isEmpty || !compressed.isEmpty else {
            sweep.error = "no RAW or HIF/JPG files in the folder"
            return sweep
        }
        let files = LocalFileSystem(uncachedReads: true)
        // Files only when it's the same folder: on a network share, with
        // these files at these sizes.
        var viaFiles: URL?
        if let url = filesFolder {
            let same = (raws + compressed).allSatisfy { entry in
                (try? files.fingerprint(of: url.appending(path: entry.name)))?.size == entry.size
            }
            guard isNetworkShare(url), same else {
                sweep.error = "the folder picked in Files isn’t the same folder on the share (names, sizes or not a network share)"
                return sweep
            }
            viaFiles = url
        }
        let mb = { (entries: [SMBEntry]) in Double(entries.reduce(0) { $0 + $1.size }) / 1e6 }
        // Plans wider than the server let us connect would run narrower
        // under the same label: left out, and said so.
        let runnable = plans.filter { $0.pieces <= connected }
        if runnable.count < plans.count {
            connectionNotes.append(("Not run", plans.filter { $0.pieces > connected }.map(\.label).joined(separator: ", ")
                + ": the server took only \(connected) connections"))
        }
        sweep.notes = [
            ("Files read", "\(raws.count) RAW (\(Int(mb(raws).rounded())) MB), \(compressed.count) HIF/JPG (\(Int(mb(compressed).rounded())) MB), whole, one file at a time"),
            ("Files route", viaFiles == nil ? "not compared (pick the same photo folder in Files)" : "the same files through Files, skipping the phone's cache"),
        ] + connectionNotes

        // Every file read once, so each finds it in the server's memory.
        let all = raws + compressed
        for (i, entry) in all.enumerated() {
            if cancelled() { sweep.stopped = true; return sweep }
            progress(.warming(i, all.count))
            _ = try? pool.read(prefix + entry.name, plan: .oneAtATime)
        }

        enum Way { case plan(SMBReadPlan), files(URL) }
        var ways: [(String, Way)] = runnable.map { ($0.label, .plan($0)) }
        if let viaFiles { ways.append(("Files", .files(viaFiles))) }
        sweep.rows = ways.map { Row(label: $0.0) }

        /// Reads `entry` whole the given way: bytes and seconds.
        func read(_ entry: SMBEntry, _ way: Way) throws -> (Int, Double) {
            let start = ProcessInfo.processInfo.systemUptime
            let bytes: Int
            switch way {
            case .plan(let plan):
                // With the listed size, as the app reads photos.
                do throws(SMBError) { bytes = try pool.read(prefix + entry.name, plan: plan, size: entry.size).count }
                catch { throw error }
            case .files(let url):
                do throws(FileSystemError) { bytes = try files.read(url.appending(path: entry.name), offset: 0, length: .max).count }
                catch { throw error }
            }
            return (bytes, ProcessInfo.processInfo.systemUptime - start)
        }

        // Side by side: each photo is read every way back to back, so a dip
        // in the Wi-Fi lands on all of them alike. The order turns from one
        // photo to the next, and runs backwards every other round, so no
        // way is always first or always last.
        let photosInOrder = raws.map { ($0, true) } + compressed.map { ($0, false) }
        for round in 0 ..< rounds {
            var totals = Array(repeating: (raw: (0, 0.0), compressed: (0, 0.0)), count: ways.count)
            for (i, (entry, isRaw)) in photosInOrder.enumerated() {
                var order = (0 ..< ways.count).map { (i + round + $0) % ways.count }
                if round % 2 == 1 { order.reverse() }
                progress(.round(round + 1, rounds, "\(i + 1) of \(photosInOrder.count): \(entry.name)"))
                for index in order {
                    if cancelled() { sweep.stopped = true; return sweep }
                    do {
                        let (bytes, seconds) = try read(entry, ways[index].1)
                        if isRaw {
                            totals[index].raw.0 += bytes
                            totals[index].raw.1 += seconds
                        } else {
                            totals[index].compressed.0 += bytes
                            totals[index].compressed.1 += seconds
                        }
                    } catch {
                        sweep.error = "\(ways[index].0), \(entry.name): \(error)"
                        return sweep
                    }
                }
            }
            // This round's speed each way: its bytes over its time.
            for index in ways.indices {
                let (rawBytes, rawSeconds) = totals[index].raw, (bytes, seconds) = totals[index].compressed
                if rawSeconds > 0 { sweep.rows[index].raw.append(Double(rawBytes) / 1e6 / rawSeconds) }
                if seconds > 0 { sweep.rows[index].compressed.append(Double(bytes) / 1e6 / seconds) }
            }
        }
        return sweep
    }

    /// The result as text to read and share.
    func text(header: [(String, String)], current: SMBReadPlan? = nil) -> String {
        var lines = ["Read settings · \(rounds) rounds · \(date.formatted(date: .abbreviated, time: .shortened))"]
        for (key, value) in header + notes { lines.append("\(key): \(value)") }
        if stopped { lines.append("Stopped before the end.") }
        if let error { lines.append("Error: \(error)") }
        lines.append("")
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count) }
        lines.append(pad("Pieces × size", 24) + pad("RAW (MB/s)", 20) + "HIF/JPG (MB/s)")
        for row in rows {
            lines.append(pad(row.label + (row.label == current?.label ? " (in use)" : ""), 24)
                         + pad(Self.summary(row.raw), 20) + Self.summary(row.compressed))
        }
        lines.append("")
        lines.append("Middle value (fastest–slowest) over the rounds. Side by side: each photo is read every way back")
        lines.append("to back before the next, the order turning from photo to photo and reversed every other round,")
        lines.append("so a Wi-Fi dip lands on all alike. Every connection is made and every file read once first,")
        lines.append("so the server has it in memory for each. Pieces × size: pieces read at once (each on its own")
        lines.append("connection) × bytes per piece; largest: the server's largest read.")
        return lines.joined(separator: "\n")
    }

    /// "+12 MB", "−3 MB", or "no change" within a megabyte.
    static func change(_ mb: Double) -> String {
        let whole = Int(mb.rounded())
        return whole == 0 ? "no change" : (whole > 0 ? "+\(whole) MB" : "−\(-whole) MB")
    }

    static func summary(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "–" }
        let sorted = values.sorted()
        let half = sorted.count / 2
        let middle = sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
        let f = { (v: Double) in v >= 100 ? String(Int(v.rounded())) : String(format: "%.1f", v) }
        return sorted.count == 1 ? f(middle) : "\(f(middle)) (\(f(sorted.last!))–\(f(sorted.first!)))"
    }
}
