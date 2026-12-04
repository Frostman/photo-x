import Foundation

/// Part of the XMP test: how many ratings per second the folder's drive
/// takes, and whether the viewer has to throttle or serialize its writes.
/// Every write is a full viewer rating (`XMPWriteQueue.apply`: uncached
/// read, smallest text edit, check, write, read-back), on the test's own
/// photos, which the XMP test restores afterwards.
///
/// - Steady writes for 5 s: one at a time with both flushes, one at a time
///   with the file flush only, and 2 and 4 photos at once (each worker owns
///   its photos, as the viewer's queue never writes one photo twice at once).
///   A slower second half than first means the drive's cache filled up.
/// - Fast-culling pace: one rating every 150 ms, 40 times; counts the
///   writes that took longer than the gap (where writes would queue up).
enum XMPBench {
    struct Level: Codable, Sendable {
        var concurrent: Int
        var method: XMPFileWrite.Method
        var writes = 0
        var failed = 0
        var perSecond: Double = 0
        var ms = Stats([])
        var firstHalfP95: Double = 0
        var secondHalfP95: Double = 0
    }

    struct Pace: Codable, Sendable {
        var gapMs: Double
        var writes = 0
        var failed = 0
        /// Writes that took longer than the gap.
        var overruns = 0
        var ms = Stats([])
    }

    struct Result: Codable, Sendable {
        var levels: [Level] = []
        var pace: Pace?
        var advice = ""
    }

    static let seconds: Double = 5
    static let paceGapMs: Double = 150
    static let paceWrites = 40

    static func run(_ photos: [PhotoEntry], drive: XMPFileWrite.Drive, cancel: CancelFlag, progress: (String) -> Void) -> Result {
        var result = Result()
        guard !photos.isEmpty else { return result }
        var plan: [(Int, XMPFileWrite.Method)] = [(1, .tempRename), (1, .tempRenameFileFlush)]
        for c in [2, 4] where c <= photos.count { plan.append((c, .tempRename)) }
        for (concurrent, method) in plan where !cancel.isSet {
            progress("XMP benchmark: \(concurrent) at a time, \(method.rawValue), \(Int(seconds)) s…")
            result.levels.append(steady(photos, concurrent: concurrent, method: method, drive: drive, cancel: cancel))
        }
        if !cancel.isSet {
            progress("XMP benchmark: one rating every \(Int(paceGapMs)) ms…")
            result.pace = pace(photos, drive: drive, cancel: cancel)
        }
        result.advice = advice(result)
        return result
    }

    private static func steady(_ photos: [PhotoEntry], concurrent: Int, method: XMPFileWrite.Method,
                               drive: XMPFileWrite.Drive, cancel: CancelFlag) -> Level {
        let samples = Samples()
        let start = Date()
        let deadline = start.addingTimeInterval(seconds)
        DispatchQueue.concurrentPerform(iterations: concurrent) { worker in
            let mine = photos.enumerated().filter { $0.offset % concurrent == worker }.map(\.element)
            // Each photo steps through 1…5 on its own, so every write changes it.
            var next = Array(repeating: worker, count: mine.count)
            var n = 0
            while Date() < deadline, !cancel.isSet {
                let k = n % mine.count
                n += 1
                let rating = next[k] % 5 + 1
                next[k] += 1
                let t = Date()
                let outcome = XMPWriteQueue.apply(rating, to: mine[k], drive: drive, method: method)
                samples.add(at: t.timeIntervalSince(start), ms: Date().timeIntervalSince(t) * 1000, outcome: outcome)
            }
        }
        let all = samples.values.sorted { $0.at < $1.at }
        var level = Level(concurrent: concurrent, method: method)
        level.writes = all.filter(\.written).count
        level.failed = all.filter(\.failed).count
        let elapsed = min(Date().timeIntervalSince(start), seconds + 10)
        level.perSecond = round1(Double(level.writes) / max(elapsed, 0.001))
        let done = all.filter(\.written)
        level.ms = Stats(done.map(\.ms))
        let half = done.count / 2
        level.firstHalfP95 = Stats(done.prefix(half).map(\.ms)).p95
        level.secondHalfP95 = Stats(done.suffix(done.count - half).map(\.ms)).p95
        return level
    }

    private static func pace(_ photos: [PhotoEntry], drive: XMPFileWrite.Drive, cancel: CancelFlag) -> Pace {
        var pace = Pace(gapMs: paceGapMs)
        var ms: [Double] = []
        let start = Date()
        for i in 0 ..< paceWrites where !cancel.isSet {
            // Start each rating on the beat; a late one starts right away.
            let due = start.addingTimeInterval(Double(i) * paceGapMs / 1000)
            let wait = due.timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let t = Date()
            // Rating i / photos.count + offset: each photo's next rating differs from its last.
            let outcome = XMPWriteQueue.apply((i / photos.count + 2) % 5 + 1, to: photos[i % photos.count],
                                              drive: drive, method: .tempRename)
            let took = Date().timeIntervalSince(t) * 1000
            ms.append(took)
            switch outcome {
            case .written, .unchanged: pace.writes += 1
            case .failed: pace.failed += 1
            }
            if took > paceGapMs { pace.overruns += 1 }
        }
        pace.ms = Stats(ms)
        return pace
    }

    /// One plain sentence for the report.
    static func advice(_ r: Result) -> String {
        guard let single = r.levels.first(where: { $0.concurrent == 1 && $0.method == .tempRename }),
              single.writes > 0 else { return "not enough data" }
        var parts: [String] = []
        parts.append("one at a time: \(single.perSecond)/s, a rating costs p95 \(single.ms.p95) ms, max \(single.ms.max) ms")
        let parallel = r.levels.filter { $0.concurrent > 1 }
        if let best = parallel.max(by: { $0.perSecond < $1.perSecond }) {
            if best.perSecond < single.perSecond * 1.2 {
                parts.append("writing \(best.concurrent) at once isn't faster (\(best.perSecond)/s): write one at a time")
            } else {
                parts.append("\(best.concurrent) at once is faster (\(best.perSecond)/s)")
            }
            if best.ms.p95 > single.ms.p95 * 2 {
                parts.append("but each write waits longer in parallel (p95 \(best.ms.p95) ms)")
            }
        }
        if single.secondHalfP95 > single.firstHalfP95 * 1.5 {
            parts.append("writes got slower over 5 s (p95 \(single.firstHalfP95) → \(single.secondHalfP95) ms): the drive's cache may fill up; throttle bursts")
        }
        if let p = r.pace {
            parts.append(p.overruns == 0
                ? "a rating every \(Int(p.gapMs)) ms never backs up"
                : "a rating every \(Int(p.gapMs)) ms backed up \(p.overruns)× (max \(p.ms.max) ms): the queue must absorb bursts")
        }
        return parts.joined(separator: "; ")
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}

/// Timings from `concurrentPerform` workers.
private final class Samples: @unchecked Sendable {
    struct Sample { var at: Double; var ms: Double; var written: Bool; var failed: Bool }
    private var items: [Sample] = []
    private let lock = NSLock()

    func add(at: Double, ms: Double, outcome: XMPWriteQueue.Outcome) {
        let written: Bool, failed: Bool
        switch outcome {
        case .written: (written, failed) = (true, false)
        case .unchanged: (written, failed) = (false, false)
        case .failed: (written, failed) = (false, true)
        }
        let s = Sample(at: at, ms: (ms * 100).rounded() / 100, written: written, failed: failed)
        lock.withLock { items.append(s) }
    }

    var values: [Sample] { lock.withLock { items } }
}

extension XMPBench.Result {
    var lines: [String] {
        var out: [String] = []
        for l in levels {
            out.append("  bench \(l.concurrent) at a time, \(l.method.rawValue): \(l.writes) ratings in \(Int(XMPBench.seconds)) s = \(l.perSecond)/s · p50 \(l.ms.p50) p95 \(l.ms.p95) max \(l.ms.max) ms · p95 first half \(l.firstHalfP95) → second \(l.secondHalfP95) ms\(l.failed > 0 ? " · \(l.failed) FAILED" : "")")
        }
        if let p = pace {
            out.append("  bench pace 1 per \(Int(p.gapMs)) ms: \(p.writes) ratings, \(p.overruns) took longer than the gap · p50 \(p.ms.p50) p95 \(p.ms.p95) max \(p.ms.max) ms\(p.failed > 0 ? " · \(p.failed) FAILED" : "")")
        }
        if !advice.isEmpty { out.append("  → \(advice)") }
        return out
    }
}
