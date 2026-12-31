import Foundation
import PhotoXFiles
import PhotoXIndexing

/// How long one real folder open took (the indexer, start to finish). Taken
/// from every open, so the cold number for each card, SSD or share builds
/// up without anyone running a benchmark.
public struct OpenRecord: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var date: Date
    public var context: LabsContext
    public var photos: Int
    public var seconds: Double
    /// The first time this folder was read since the app launched.
    public var firstThisLaunch: Bool
    public var thermalStart: String
    public var thermalEnd: String

    public init(date: Date, context: LabsContext, photos: Int, seconds: Double, firstThisLaunch: Bool,
                thermalStart: String, thermalEnd: String) {
        self.date = date
        self.context = context
        self.photos = photos
        self.seconds = seconds
        self.firstThisLaunch = firstThisLaunch
        self.thermalStart = thermalStart
        self.thermalEnd = thermalEnd
    }

    public var photosPerSecond: Double { seconds > 0 ? Double(photos) / seconds : 0 }
}

/// Whether a folder's volume looks the same as the last time a folder of
/// that name was opened or tested (a card replugged, a share reconnected).
public enum VolumeCheck: Sendable, Equatable {
    case first
    case same
    case changed
    case unknown
}

/// Labs results kept on this device (the app's own container, never next to
/// the photos). Newest first, capped.
public final class LabsHistory: @unchecked Sendable {
    public struct Contents: Codable, Sendable, Equatable {
        public var runs: [BenchmarkResult] = []
        public var opens: [OpenRecord] = []
        /// Last volume seen per folder name, for the folder check.
        public var volumes: [String: VolumeIdentity] = [:]
        /// The card check's readings (nil: none, or an earlier build's file).
        public var cards: [CardReading]?
    }

    public static let cap = 100

    private let url: URL?
    private let lock = NSLock()
    private var contents: Contents

    /// `url` nil keeps everything in memory (tests, or a container that
    /// can't be written).
    public init(url: URL?) {
        self.url = url
        contents = url.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
    }

    public var current: Contents { lock.withLock { contents } }

    public func add(_ run: BenchmarkResult) {
        change { $0.runs.insert(run, at: 0); $0.runs = Array($0.runs.prefix(Self.cap)) }
    }

    public func add(_ open: OpenRecord) {
        change { $0.opens.insert(open, at: 0); $0.opens = Array($0.opens.prefix(Self.cap)) }
    }

    /// Compares `identity` with the last one seen for `folderName`, then
    /// remembers it.
    @discardableResult
    public func checkVolume(folderName: String, identity: VolumeIdentity?) -> VolumeCheck {
        guard let identity else { return .unknown }
        var check = VolumeCheck.first
        change {
            if let last = $0.volumes[folderName] { check = last == identity ? .same : .changed }
            $0.volumes[folderName] = identity
        }
        return check
    }

    public func add(_ card: CardReading) {
        change { $0.cards = Array(([card] + ($0.cards ?? [])).prefix(Self.cap)) }
    }

    /// Everything but the card readings: those compare cards over days.
    public func clear() { change { $0 = Contents(cards: $0.cards) } }

    public func clearCards() { change { $0.cards = nil } }

    private func change(_ body: (inout Contents) -> Void) {
        let data: Data? = lock.withLock {
            body(&contents)
            return try? JSONEncoder().encode(contents)
        }
        guard let url, let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Plain text for sharing results. Folder and volume names are left out
/// unless `includeNames`; nothing else in a result names the user.
public enum LabsReport {
    public static func text(_ run: BenchmarkResult, includeNames: Bool) -> String {
        var lines = [header("Benchmark", run.date, run.context, includeNames: includeNames)]
        var status = run.repeatRun ? "repeat run (some reads may come from memory)" : "first read since launch"
        if run.stopped { status += ", stopped early" }
        if let error = run.error { status += ", error: \(error)" }
        lines.append(status)
        lines.append("Index: \(run.indexed) of \(run.photos) photos in \(f(run.indexSeconds)) s, \(f(run.photosPerSecond)) photos/s")
        if let list = run.listMs { lines.append("  listing \(f(list)) ms") }
        lines.append("  file info " + ms(run.fingerprintMs))
        lines.append("  photo header reads " + ms(run.photoReadMs) + ", \(f(run.photoReadKB.p50)) KB median")
        lines.append("  sidecar reads " + ms(run.sidecarReadMs))
        if run.problems > 0 { lines.append("  photos with problems: \(run.problems)") }
        if let decode = run.thumbnailDecodeMs, decode.n > 0 {
            lines.append("Grid thumbnails: decode " + ms(decode)
                + (run.thumbnailBandsMs.map { "; black-band removal " + ms($0) } ?? ""))
        }
        lines.append("Viewer loads (HIF/JPG, or a lone RAW's embedded JPEG):")
        lines.append("  screen size (\(run.screenPixels) px) " + ms(run.screenLoadMs))
        lines.append("  full size " + ms(run.fullLoadMs))
        if let read = run.loadReadMs {
            lines.append("  of which reading the file " + ms(read)
                + (run.loadReadMB.map { $0.n > 0 ? ", \(f($0.p50)) MB median" : "" } ?? ""))
            if let decode = run.screenDecodeMs { lines.append("  of which decoding at screen size " + ms(decode)) }
            if let decode = run.fullDecodeMs { lines.append("  of which decoding at full size " + ms(decode)) }
        }
        if run.loadFailures > 0 { lines.append("  failed: \(run.loadFailures)") }
        if let h = run.histogramMs, h.n > 0 { lines.append("Details histogram (screen-size image) " + ms(h)) }
        lines += raw(run)
        lines.append("Whole-file reads: RAW " + rate(run.rawReadMBps) + "; HIF/JPG " + rate(run.hifJPGReadMBps))
        if let passes = run.parallel, let first = passes.first {
            lines.append("Indexing \(first.photos) photos again, after the first index (photos read at a time):")
            var seen = Set<Int>()
            for pass in passes {
                let again = seen.insert(pass.inFlight).inserted ? "" : " again"
                let setting = pass.inFlight != (run.indexInFlight ?? Indexer.defaultInFlight) ? ""
                    : run.indexInFlight == nil ? " (the app's setting)" : " (this run's setting)"
                lines.append("  \(pass.inFlight) at a time\(again)\(setting): \(f(pass.seconds)) s, "
                    + "\(f(pass.photosPerSecond)) photos/s"
                    + (pass.peakCalls.map { "; at most \($0) file calls at once" } ?? ""))
            }
        }
        lines.append("Heat: \(run.thermalStart) → \(run.thermalEnd); whole run \(f(run.seconds)) s")
        return lines.joined(separator: "\n")
    }

    /// The RAW section; empty for results saved before it.
    static func raw(_ run: BenchmarkResult) -> [String] {
        guard let screen = run.rawScreenLoadMs else { return [] }
        var lines = ["RAW (Show RAW, decoded by Core Image):"]
        if let warm = run.rawWarmUpMs {
            lines.append("  Core Image start-up (first RAW decode since launch) \(f(warm)) ms")
        } else if screen.n > 0 {
            lines.append("  Core Image had already started this launch")
        }
        lines.append("  screen size (\(run.screenPixels) px) " + ms(screen))
        if let full = run.rawFullLoadMs { lines.append("  full size " + ms(full)) }
        if let read = run.rawReadMs {
            lines.append("  of which reading the ARW " + ms(read)
                + (run.rawReadMB.map { $0.n > 0 ? ", \(f($0.p50)) MB median" : "" } ?? ""))
        }
        if let d = run.rawScreenDecodeMs { lines.append("  of which decoding at screen size " + ms(d)) }
        if let d = run.rawFullDecodeMs { lines.append("  of which decoding at full size " + ms(d)) }
        lines += memory(run)
        if let n = run.rawFailures, n > 0 { lines.append("  failed: \(n)") }
        if let n = run.rawUnsupported, n > 0 { lines.append("  camera not supported by this system: \(n)") }
        return lines
    }

    /// The app's memory around the RAW stage; empty when nothing was read.
    static func memory(_ run: BenchmarkResult) -> [String] {
        var parts: [String] = []
        if let limit = run.memoryLimitMB { parts.append("iOS limit \(f(limit)) MB") }
        if let before = run.rawMemoryBeforeMB { parts.append("before RAW \(f(before)) MB") }
        if let m = run.rawFullMemoryMB, m.n > 0 { parts.append("with a full-size RAW held \(mbRange(m))") }
        if let m = run.rawMemoryAfterMB, m.n > 0 { parts.append("after letting go of it \(mbRange(m))") }
        if let cleared = run.rawMemoryClearedMB { parts.append("after clearing Core Image's caches \(f(cleared)) MB") }
        if let peak = run.memoryPeakMB { parts.append("most since launch \(f(peak)) MB") }
        guard !parts.isEmpty else { return [] }
        return ["  app memory: " + parts.joined(separator: "; ")]
    }

    static func mbRange(_ s: Stats) -> String { "median \(f(s.p50)) MB, max \(f(s.max)) MB" }

    public static func text(_ open: OpenRecord, includeNames: Bool) -> String {
        [header("Folder open", open.date, open.context, includeNames: includeNames),
         "\(open.photos) photos in \(f(open.seconds)) s, \(f(open.photosPerSecond)) photos/s, "
             + (open.firstThisLaunch ? "first read since launch" : "read before since launch"),
         "Heat: \(open.thermalStart) → \(open.thermalEnd)"].joined(separator: "\n")
    }

    public static func text(_ contents: LabsHistory.Contents, includeNames: Bool) -> String {
        let items: [(Date, String)] = contents.runs.map { ($0.date, text($0, includeNames: includeNames)) }
            + contents.opens.map { ($0.date, text($0, includeNames: includeNames)) }
        return items.sorted { $0.0 > $1.0 }.map(\.1).joined(separator: "\n\n")
    }

    static func header(_ title: String, _ date: Date, _ c: LabsContext, includeNames: Bool) -> String {
        var place = locationName(c.location)
        if includeNames {
            place += " “\(c.folderName)”"
            if let volume = c.volumeName { place += " on “\(volume)”" }
        }
        if let connection = c.connection { place += " (\(connection))" }
        let windows = (c.windows ?? 1) > 1 ? " · \(c.windows ?? 1) PhotoX windows open" : ""
        return "\(title) · \(localTime(date))"
            + " · \(c.device), iOS \(c.system) · \(place)" + windows
    }

    /// Local date and time, `2026-12-08 10:43`.
    static func localTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    public static func locationName(_ raw: String) -> String {
        switch raw {
        case FolderLocation.Kind.card.rawValue: "card or drive"
        case FolderLocation.Kind.networkShare.rawValue: "network share"
        case FolderLocation.Kind.onDevice.rawValue: "on this device"
        case "directSMB": "direct SMB"
        default: raw
        }
    }

    static func f(_ v: Double) -> String {
        if v >= 100 { return String(Int(v.rounded())) }
        return String(format: v < 1 ? "%.2f" : "%.1f", v)
    }

    static func ms(_ s: Stats) -> String {
        s.n == 0 ? "–" : "median \(f(s.p50)) ms, p95 \(f(s.p95)) ms, max \(f(s.max)) ms (\(s.n))"
    }

    static func rate(_ s: Stats) -> String {
        s.n == 0 ? "–" : "median \(f(s.p50)) MB/s, slowest \(f(s.min)) MB/s (\(s.n))"
    }
}
