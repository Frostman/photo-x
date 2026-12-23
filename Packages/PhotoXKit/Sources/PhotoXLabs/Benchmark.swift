import Darwin
import Foundation
#if os(iOS)
import os
#endif
import PhotoXFiles
import PhotoXImaging
import PhotoXIndexing
import PhotoXModel

/// Where and on what a run happened. Folder and volume names stay on the
/// device: shared text leaves them out unless the user adds them.
public struct LabsContext: Codable, Sendable, Equatable {
    /// Model identifier (`iPad16,3`), never the user's device name.
    public var device: String
    public var system: String
    /// `FolderLocation.Kind` raw value: card, networkShare, onDevice.
    public var location: String
    public var folderName: String
    public var volumeName: String?
    /// PhotoX windows open during the run (nil: one, or recorded before
    /// windows): another window's work skews the numbers.
    public var windows: Int?
    /// How a direct connection was made (`SMB 3.1.1, encrypted
    /// (AES-128-CCM)`); nil for folders opened through Files.
    public var connection: String?

    public init(device: String, system: String, location: String, folderName: String, volumeName: String?, windows: Int? = nil,
                connection: String? = nil) {
        self.device = device
        self.system = system
        self.location = location
        self.folderName = folderName
        self.volumeName = volumeName
        self.windows = windows
        self.connection = connection
    }
}

/// One benchmark run on one folder. Counts and timings only.
public struct BenchmarkResult: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var date: Date
    public var context: LabsContext
    /// The folder was already read since the app launched (opened as a
    /// shoot or benchmarked), so some reads may come from memory.
    public var repeatRun: Bool
    /// Stopped before the end; the numbers cover what was done.
    public var stopped = false
    public var error: String?
    public var thermalStart: String
    public var thermalEnd = ""
    public var seconds = 0.0

    // The real indexer over the whole folder.
    public var photos = 0
    public var indexed = 0
    public var indexSeconds = 0.0
    public var listMs: Double?
    public var fingerprintMs = Stats([])
    public var photoReadMs = Stats([])
    public var photoReadKB = Stats([])
    public var sidecarReadMs = Stats([])
    public var problems = 0

    // The viewer's image loading, on a few photos spread through the shoot.
    public var screenLoadMs = Stats([])
    public var fullLoadMs = Stats([])
    public var screenPixels = 0
    /// Photos the indexer read at a time, when not the app's setting (a
    /// direct-SMB run can use more).
    public var indexInFlight: Int?
    public var loadFailures = 0

    // The same loads split: reading the bytes, then decoding them. Nil in
    // results saved before the split (as are the fields below).
    public var loadReadMs: Stats?
    public var loadReadMB: Stats?
    public var screenDecodeMs: Stats?
    public var fullDecodeMs: Stats?

    // Grid thumbnails as the grid makes them: decoding the embedded JPEG,
    // then removing its black bands. Nil in results saved before.
    public var thumbnailDecodeMs: Stats?
    public var thumbnailBandsMs: Stats?

    /// The details panel's histogram, from the screen-size image. Nil in
    /// results saved before (as are the RAW fields below).
    public var histogramMs: Stats?

    // RAW, as "Show RAW" loads it: the whole ARW read, then decoded by Core
    // Image at screen size and at full size.
    /// Core Image's first RAW decode since launch (a tiny one, as the viewer
    /// warms up); nil when it had already run.
    public var rawWarmUpMs: Double?
    public var rawReadMs: Stats?
    public var rawReadMB: Stats?
    public var rawScreenDecodeMs: Stats?
    public var rawFullDecodeMs: Stats?
    /// Read plus screen-size decode: the wait after tapping "Show RAW".
    public var rawScreenLoadMs: Stats?
    /// Read plus full-size decode: the wait for RAW at 100%.
    public var rawFullLoadMs: Stats?
    /// The app's memory right after each full-size decode, the image still held.
    public var rawFullMemoryMB: Stats?
    /// The app's memory before the RAW stage, after each photo's images
    /// are released, and once Core Image's caches are cleared at the end.
    public var rawMemoryBeforeMB: Double?
    public var rawMemoryAfterMB: Stats?
    public var rawMemoryClearedMB: Double?
    /// The most the app has used since launch, read at the end of the stage.
    public var memoryPeakMB: Double?
    /// What iOS lets the app use: memory in use plus what's left before
    /// it's stopped. Nil where the system doesn't say (macOS).
    public var memoryLimitMB: Double?
    public var rawFailures: Int?
    /// Photos whose camera this system's Core Image can't decode.
    public var rawUnsupported: Int?

    // Whole-file reads in 8 MB chunks.
    public var rawReadMBps = Stats([])
    public var hifJPGReadMBps = Stats([])

    /// Indexing part of the folder again with different numbers of photos
    /// read at a time.
    public var parallel: [ParallelRun]?

    public var photosPerSecond: Double { indexSeconds > 0 ? Double(indexed) / indexSeconds : 0 }
}

/// One indexing pass of the parallel-reads comparison.
public struct ParallelRun: Codable, Sendable, Equatable {
    /// Photos the indexer was asked to read at a time.
    public var inFlight: Int
    public var photos: Int
    public var seconds: Double
    /// File calls that really ran at once, at most: the indexer's blocking
    /// reads share Swift's thread pool (about one thread per core), so this
    /// can stay below `inFlight`. Nil in results saved before it was taken.
    public var peakCalls: Int?

    public init(inFlight: Int, photos: Int, seconds: Double, peakCalls: Int? = nil) {
        self.inFlight = inFlight
        self.photos = photos
        self.seconds = seconds
        self.peakCalls = peakCalls
    }

    public var photosPerSecond: Double { seconds > 0 ? Double(photos) / seconds : 0 }
}

/// Runs a benchmark on one folder. Read-only: files are only opened for
/// reading, through the given file system, and nothing is written anywhere
/// near the photos. Uses the app's own code paths (the indexer, the
/// viewer's image loader) through a `TimingFileSystem`, never a loader of
/// its own.
public enum Benchmark {
    public enum Phase: Sendable, Equatable {
        case indexing(done: Int, total: Int)
        case loading(done: Int, total: Int)
        case decodingRAW(done: Int, total: Int)
        case reading(done: Int, total: Int)
        case comparing(inFlight: Int, done: Int, total: Int)
    }

    public static let loadCount = 8
    public static let readCount = 5
    /// RAW loads: fewer, as a full-size one takes seconds and ~200 MB.
    public static let rawCount = 5
    /// Photos indexed in each pass of the parallel-reads comparison.
    public static let compareCount = 200
    /// Photos read at a time in each pass, in order. The app's setting comes
    /// again at the end: if the two differ a lot, caching moved the numbers.
    public static let compareInFlight = compareInFlight(setting: Indexer.defaultInFlight)

    /// The passes for a run that indexes `setting` at a time: the setting,
    /// 2, 8 and 16 (whichever differ from it), the setting again.
    public static func compareInFlight(setting: Int) -> [Int] {
        [setting] + [2, 8, 16].filter { $0 != setting } + [setting]
    }
    static let chunk = 8 * 1024 * 1024

    /// Stops when the task is cancelled, keeping what was measured.
    public static func run(_ folder: URL, using base: any FileSystem, context: LabsContext, repeatRun: Bool,
                           screenPixels: Int, inFlight: Int = Indexer.defaultInFlight,
                           clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                           thermal: @Sendable () -> String = Benchmark.thermalState,
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async -> BenchmarkResult {
        let start = clock()
        var result = BenchmarkResult(date: Date(), context: context, repeatRun: repeatRun, thermalStart: thermal())
        result.screenPixels = screenPixels
        if inFlight != Indexer.defaultInFlight { result.indexInFlight = inFlight }
        let timing = TimingFileSystem(base, clock: clock)
        let doneBox = Box(0)

        // 1. The real indexer over the whole folder.
        var index: ShootIndex?
        let indexStart = clock()
        do {
            index = try await Indexer.index(folder, using: timing, inFlight: inFlight, progress: { p in
                doneBox.set(p.done)
                progress(.indexing(done: p.done, total: p.total))
            })
        } catch is CancellationError {
            result.stopped = true
        } catch {
            result.error = Self.nameless(error)
        }
        result.indexSeconds = clock() - indexStart
        result.indexed = index?.photos.count ?? doneBox.value
        result.photos = index?.photos.count ?? 0
        result.listMs = timing.samples(.list).first.map { Stats.round($0.ms) }
        result.fingerprintMs = Stats(timing.samples(.fingerprint).map(\.ms))
        let reads = timing.samples(.photoRead)
        result.photoReadMs = Stats(reads.map(\.ms))
        result.photoReadKB = Stats(reads.map { Double($0.bytes) / 1024 })
        result.sidecarReadMs = Stats(timing.samples(.sidecarRead).map(\.ms))
        result.problems = index?.photos.count { $0.problem != nil } ?? 0

        if let index, !Task.isCancelled {
            let photos = index.photos.filter { ImageLoader.source(of: $0.photo, embeddedJPEGs: $0.embeddedJPEGs) != nil }
            let loaded = spread(photos, count: loadCount)

            // Grid thumbnails (from memory: the indexer already read them).
            var decodes: [Double] = [], bands: [Double] = []
            for photo in spread(index.photos.filter { $0.thumbnail != nil }, count: compareCount) {
                let t = clock()
                guard let data = photo.thumbnail, let image = ThumbnailBands.decode(data) else { continue }
                let decoded = clock()
                _ = ThumbnailBands.cropped(image, photoSize: photo.metadata?.pixelSize)
                decodes.append((decoded - t) * 1000)
                bands.append((clock() - decoded) * 1000)
            }
            result.thumbnailDecodeMs = Stats(decodes)
            result.thumbnailBandsMs = Stats(bands)

            // 2. The viewer's image loading, read once and decoded at screen
            // size and at full size. A load is the read plus one decode.
            var reads: [Double] = [], readMB: [Double] = []
            var screenDecode: [Double] = [], fullDecode: [Double] = []
            var screen: [Double] = [], full: [Double] = []
            var histograms: [Double] = []
            for (i, photo) in loaded.enumerated() {
                if Task.isCancelled { result.stopped = true; break }
                progress(.loading(done: i, total: loaded.count))
                let readStart = clock()
                let data: Data
                do {
                    data = try ImageLoader.read(photo.photo, embeddedJPEGs: photo.embeddedJPEGs, in: index.folder,
                                                using: base)
                } catch {
                    result.loadFailures += 2
                    continue
                }
                let readMs = (clock() - readStart) * 1000
                reads.append(readMs)
                readMB.append(Double(data.count) / 1e6)
                for size in [Optional(screenPixels), nil] {
                    let t = clock()
                    do {
                        let image = try ImageDecoder.decode(data, maxPixelSize: size,
                                                            orientation: ImageLoader.fallbackOrientation(
                                                                photo.photo, embeddedJPEGs: photo.embeddedJPEGs,
                                                                photo.metadata?.displayOrientation ?? .up))
                        let ms = (clock() - t) * 1000
                        if size != nil {
                            screenDecode.append(ms)
                            screen.append(readMs + ms)
                            let h = clock()
                            _ = RGBHistogram(image)
                            histograms.append((clock() - h) * 1000)
                        } else {
                            fullDecode.append(ms)
                            full.append(readMs + ms)
                        }
                    } catch {
                        result.loadFailures += 1
                    }
                }
            }
            result.screenLoadMs = Stats(screen)
            result.fullLoadMs = Stats(full)
            result.loadReadMs = Stats(reads)
            result.loadReadMB = Stats(readMB)
            result.screenDecodeMs = Stats(screenDecode)
            result.fullDecodeMs = Stats(fullDecode)
            result.histogramMs = Stats(histograms)

            // 3. RAW as the viewer shows it.
            let loadedIDs = Set(loaded.map(\.id))
            let rawPhotos = spread(index.photos.filter { $0.photo.raw != nil && !loadedIDs.contains($0.id) },
                                   count: rawCount)
            if !Task.isCancelled {
                let raw = rawLoads(rawPhotos, in: index.folder, using: base, screenPixels: screenPixels, clock: clock,
                                   progress: progress)
                raw.apply(to: &result)
                if Task.isCancelled { result.stopped = true }
            }

            // 4. Whole-file read speed on photos the loads didn't touch.
            let used = Set((loaded + rawPhotos).map(\.id))
            let rest = index.photos.filter { !used.contains($0.id) }
            let raws = spread(rest.filter { $0.photo.raw != nil }, count: readCount).compactMap(\.photo.raw)
            let hifs = spread(rest.filter { $0.photo.compressed != nil }, count: readCount).compactMap(\.photo.compressed)
            let files = raws.map { ($0, true) } + hifs.map { ($0, false) }
            var rawRates: [Double] = [], hifRates: [Double] = []
            for (i, (file, isRaw)) in files.enumerated() {
                if Task.isCancelled { result.stopped = true; break }
                progress(.reading(done: i, total: files.count))
                if let rate = readSpeed(index.folder.appending(path: file.name), using: base, clock: clock) {
                    if isRaw { rawRates.append(rate) } else { hifRates.append(rate) }
                }
            }
            result.rawReadMBps = Stats(rawRates)
            result.hifJPGReadMBps = Stats(hifRates)

            // 5. Parallel reads: the real indexer again on part of the folder,
            // reading different numbers of photos at a time. Every pass comes
            // after the first index, so all start from the same warm state.
            if !Task.isCancelled {
                result.parallel = await compare(index, using: base, setting: inFlight, clock: clock, progress: progress)
                if Task.isCancelled { result.stopped = true }
            }
        }
        if Task.isCancelled { result.stopped = true }
        result.thermalEnd = thermal()
        result.seconds = clock() - start
        return result
    }

    /// RAW loads of `photos` through the viewer's own path
    /// (`ImageLoader.readRAW`, `RawDecoder`). Warms Core Image up first,
    /// timing it, if nothing has this launch. Stops at cancellation.
    static func rawLoads(_ photos: [IndexedPhoto], in folder: URL, using fs: any FileSystem, screenPixels: Int,
                         clock: @Sendable () -> Double,
                         progress: @Sendable (Phase) -> Void) -> RawLoads {
        var out = RawLoads()
        let before = memory()
        out.memoryBeforeMB = before?.inUse
        out.memoryLimitMB = before?.limit
        for (i, photo) in photos.enumerated() {
            if Task.isCancelled { break }
            autoreleasepool { rawLoad(photo, index: i, of: photos.count, in: folder, using: fs, screenPixels: screenPixels,
                                      clock: clock, progress: progress, into: &out) }
            if let after = memory() { out.memoryAfterMB.append(after.inUse) }
        }
        RawDecoder.clearCaches()
        let end = memory()
        out.memoryClearedMB = end?.inUse
        out.memoryPeakMB = end?.peak
        return out
    }

    /// One photo of `rawLoads`; its images and bytes are released on return.
    private static func rawLoad(_ photo: IndexedPhoto, index i: Int, of count: Int, in folder: URL,
                                using fs: any FileSystem, screenPixels: Int, clock: @Sendable () -> Double,
                                progress: @Sendable (Phase) -> Void, into out: inout RawLoads) {
        progress(.decodingRAW(done: i, total: count))
        guard ImageLoader.canDecodeRAW(photo.photo, cameraModel: photo.metadata?.model) else {
            out.unsupported += 1
            return
        }
        let readStart = clock()
        guard let data = try? ImageLoader.readRAW(photo.photo, in: folder, using: fs) else {
            out.failures += 2
            return
        }
        let readMs = (clock() - readStart) * 1000
        out.read.append(readMs)
        out.readMB.append(Double(data.count) / 1e6)
        if !RawDecoder.isWarm {
            let t = clock()
            RawDecoder.warmUp(with: data, kind: ImageLoader.rawKind(photo.photo))
            out.warmUpMs = Stats.round((clock() - t) * 1000)
        }
        for size in [Optional(screenPixels), nil] {
            let t = clock()
            guard let image = try? RawDecoder.decode(data, kind: ImageLoader.rawKind(photo.photo), maxPixelSize: size) else {
                out.failures += 1
                continue
            }
            let ms = (clock() - t) * 1000
            if size != nil {
                out.screenDecode.append(ms)
                out.screen.append(readMs + ms)
            } else {
                out.fullDecode.append(ms)
                out.full.append(readMs + ms)
                if let mb = memory()?.inUse { out.fullMemoryMB.append(mb) }
            }
            withExtendedLifetime(image) {}
        }
    }

    struct RawLoads {
        var warmUpMs: Double?
        var read: [Double] = [], readMB: [Double] = []
        var screenDecode: [Double] = [], fullDecode: [Double] = []
        var screen: [Double] = [], full: [Double] = []
        var fullMemoryMB: [Double] = []
        var memoryBeforeMB: Double?, memoryLimitMB: Double?
        var memoryAfterMB: [Double] = []
        var memoryClearedMB: Double?, memoryPeakMB: Double?
        var failures = 0, unsupported = 0

        func apply(to result: inout BenchmarkResult) {
            result.rawWarmUpMs = warmUpMs
            result.rawReadMs = Stats(read)
            result.rawReadMB = Stats(readMB)
            result.rawScreenDecodeMs = Stats(screenDecode)
            result.rawFullDecodeMs = Stats(fullDecode)
            result.rawScreenLoadMs = Stats(screen)
            result.rawFullLoadMs = Stats(full)
            result.rawFullMemoryMB = Stats(fullMemoryMB)
            result.rawMemoryBeforeMB = memoryBeforeMB.map(Stats.round)
            result.rawMemoryAfterMB = Stats(memoryAfterMB)
            result.rawMemoryClearedMB = memoryClearedMB.map(Stats.round)
            result.memoryPeakMB = memoryPeakMB.map(Stats.round)
            result.memoryLimitMB = memoryLimitMB.map(Stats.round)
            result.rawFailures = failures
            result.rawUnsupported = unsupported
        }
    }

    /// The app's memory footprint (what iOS counts against its limit), the
    /// most it has been since launch, and (on iOS) the limit, all in MB.
    public static func memory() -> (inUse: Double, peak: Double, limit: Double?)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let mb = 1_048_576.0
        let inUse = Double(info.phys_footprint) / mb
        #if os(iOS)
        let limit: Double? = inUse + Double(os_proc_available_memory()) / mb
        #else
        let limit: Double? = nil
        #endif
        return (inUse, Double(info.ledger_phys_footprint_peak) / mb, limit)
    }

    /// Indexes up to `compareCount` photos of `index` once per
    /// `compareInFlight` entry. Stops at cancellation, keeping finished passes.
    static func compare(_ index: ShootIndex, using base: any FileSystem, setting: Int = Indexer.defaultInFlight,
                        clock: @escaping @Sendable () -> Double,
                        progress: @escaping @Sendable (Phase) -> Void) async -> [ParallelRun] {
        let sample = spread(index.photos, count: compareCount).map(\.photo)
        let names = Set(sample.flatMap { p in
            ([p.raw, p.compressed, p.sidecar, p.voiceMemo].compactMap { $0 } + p.ignored).map(\.name)
        })
        var runs: [ParallelRun] = []
        for inFlight in compareInFlight(setting: setting) {
            if Task.isCancelled { break }
            let subset = SubsetFileSystem(base, names: names)
            let start = clock()
            guard let pass = try? await Indexer.index(index.folder, using: subset, inFlight: inFlight, clock: clock,
                                                      progress: { p in
                                                          progress(.comparing(inFlight: inFlight, done: p.done, total: p.total))
                                                      }) else { break }
            runs.append(ParallelRun(inFlight: inFlight, photos: pass.photos.count, seconds: clock() - start,
                                    peakCalls: subset.peakCalls))
        }
        return runs
    }

    /// Up to `count` items spread evenly through `items`, first and last included.
    static func spread<T>(_ items: [T], count: Int) -> [T] {
        guard items.count > count, count > 1 else { return Array(items.prefix(count)) }
        return (0 ..< count).map { items[$0 * (items.count - 1) / (count - 1)] }
    }

    /// MB/s reading the whole file in 8 MB chunks; nil if a read fails or
    /// the file is empty.
    static func readSpeed(_ url: URL, using fs: any FileSystem, clock: @Sendable () -> Double) -> Double? {
        let start = clock()
        var offset: Int64 = 0
        while true {
            guard let data = try? fs.read(url, offset: offset, length: chunk) else { return nil }
            offset += Int64(data.count)
            if data.count < chunk { break }
        }
        let seconds = clock() - start
        guard offset > 0, seconds > 0 else { return nil }
        return Double(offset) / 1e6 / seconds
    }

    /// An error as kept in a result: what failed and why, never a file or
    /// folder name (results are shared as text with names left out).
    static func nameless(_ error: any Error) -> String {
        if let error = error as? FileSystemError {
            return "\(error.operation.rawValue): \(String(cString: strerror(error.code))) (errno \(error.code))"
        }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    public static func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

/// A value shared with a `@Sendable` progress callback.
final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func set(_ value: T) { lock.withLock { stored = value } }
}

/// Shows only the named files when listing a folder; everything else goes
/// to `base` unchanged. Lets the real indexer run on part of a folder.
/// Counts the most calls that were running at once.
final class SubsetFileSystem: FileSystem, @unchecked Sendable {
    private let base: any FileSystem
    private let names: Set<String>
    private let lock = NSLock()
    private var running = 0
    private var peak = 0

    init(_ base: any FileSystem, names: Set<String>) {
        self.base = base
        self.names = names
    }

    var peakCalls: Int { lock.withLock { peak } }

    private func counted<T>(_ body: () throws(FileSystemError) -> T) throws(FileSystemError) -> T {
        lock.withLock {
            running += 1
            peak = max(peak, running)
        }
        defer { lock.withLock { running -= 1 } }
        return try body()
    }

    func names(in folder: URL) throws(FileSystemError) -> [String] {
        try counted { () throws(FileSystemError) in try base.names(in: folder).filter(names.contains) }
    }

    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
        try counted { () throws(FileSystemError) in try base.fingerprint(of: file) }
    }

    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        try counted { () throws(FileSystemError) in try base.read(file, offset: offset, length: length) }
    }
}
