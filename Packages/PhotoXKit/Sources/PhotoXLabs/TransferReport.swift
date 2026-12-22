import Foundation

/// A transfer benchmark as plain text, routes side by side, for the screen
/// and for sharing. Counts and timings only: no file, folder, share or
/// server names.
public enum TransferReport {
    public static func text(_ r: TransferResult) -> String {
        var lines: [String] = []
        var head = "Transfer benchmark · \(r.plan.rounds) rounds · \(r.photoCount.formatted()) photos"
        if let same = r.sameFolder { head += same ? " · same folder both ways" : " · NOT the same folder both ways" }
        lines.append(head)
        lines.append(r.date.formatted(date: .abbreviated, time: .shortened) + String(format: " · %.0f s", r.seconds))
        for key in r.notes.keys.sorted() { lines.append("\(key): \(r.notes[key] ?? "")") }
        if r.reusedPhotos { lines.append("Too few photos: some were read more than once (cache may help).") }
        if r.stopped { lines.append("Stopped before the end.") }
        if let error = r.error { lines.append("Error: \(error)") }
        lines.append("")

        let width = 22
        let columns = r.routes.map(\.label)
        func row(_ name: String, _ values: [String]) -> String {
            name.padding(toLength: width, withPad: " ", startingAt: 0)
                + values.map { $0.padding(toLength: 16, withPad: " ", startingAt: 0) }.joined()
        }
        func p50(_ v: [Double]) -> String { v.isEmpty ? "–" : f(Stats(v).p50) }
        func spread(_ v: [Double]) -> String {
            guard !v.isEmpty else { return "–" }
            let s = Stats(v)
            return "\(f(s.p50)) (\(f(s.min))–\(f(s.max)))"
        }
        lines.append(row("", columns))
        lines.append(row("List (ms)", r.routes.map { spread($0.listMs) }))
        lines.append(row("Stat (ms)", r.routes.map { spread($0.statMs) }))
        lines.append(row("Head \(r.plan.headBytes / 1024) KB (ms)", r.routes.map { spread($0.headMs) }))
        lines.append(row("Heads ×\(r.plan.parallel) (photos/s)", r.routes.map { spread($0.parallelPhotosPerSecond) }))
        lines.append(row("HIF/JPG read (MB/s)", r.routes.map { spread($0.hifMBps) }))
        lines.append(row("RAW read (MB/s)", r.routes.map { spread($0.rawMBps) }))
        if r.exported {
            lines.append(row("Export (MB/s)", r.routes.map { spread($0.exportMBps) }))
            lines.append(row("  write+flush (ms)", r.routes.map { p50($0.exportWriteMs) }))
            lines.append(row("  rename (ms)", r.routes.map { p50($0.exportRenameMs) }))
            lines.append(row("  folder flush (ms)", r.routes.map { $0.exportSyncMs.isEmpty ? "n/a" : p50($0.exportSyncMs) }))
            lines.append(row("Read back (MB/s)", r.routes.map { spread($0.readBackMBps) }))
            lines.append(row("Same bytes back", r.routes.map { $0.verified.map { $0 ? "yes" : "NO" } ?? "–" }))
            lines.append(row("Cleanup (ms)", r.routes.map { p50($0.cleanupMs) }))
        }
        lines.append(row("Errors", r.routes.map { "\($0.errors.count)" }))
        for route in r.routes {
            for (error, count) in Dictionary(grouping: route.errors, by: { $0 }).mapValues(\.count).sorted(by: { $0.value > $1.value }).prefix(5) {
                lines.append("  \(route.label): \(error)" + (count > 1 ? " ×\(count)" : ""))
            }
            if !route.foreign.isEmpty {
                lines.append("  \(route.label): left \(route.foreign.count) item(s) it didn't make in its benchmark folder")
            }
        }
        lines.append("")
        lines.append("Middle value (fastest–slowest) over all rounds; the routes take turns going first.")
        lines.append("Files reads skip the page cache, but its listings and sizes may come from the system's own")
        lines.append("cache, and its read-back may come from just-written memory. Export MB/s: write and rename;")
        lines.append("the folder flush (Files only) is shown on its own.")
        return lines.joined(separator: "\n")
    }

    static func f(_ v: Double) -> String {
        if v >= 100 { return String(Int(v.rounded())) }
        if v >= 10 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }
}
