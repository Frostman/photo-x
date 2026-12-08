import Foundation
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

    public init(device: String, system: String, location: String, folderName: String, volumeName: String?) {
        self.device = device
        self.system = system
        self.location = location
        self.folderName = folderName
        self.volumeName = volumeName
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
    public var loadFailures = 0

    // Whole-file reads in 8 MB chunks.
    public var rawReadMBps = Stats([])
    public var hifJPGReadMBps = Stats([])

    public var photosPerSecond: Double { indexSeconds > 0 ? Double(indexed) / indexSeconds : 0 }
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
        case reading(done: Int, total: Int)
    }

    public static let loadCount = 8
    public static let readCount = 5
    static let chunk = 8 * 1024 * 1024

    /// Stops when the task is cancelled, keeping what was measured.
    public static func run(_ folder: URL, using base: any FileSystem, context: LabsContext, repeatRun: Bool,
                           screenPixels: Int,
                           clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                           thermal: @Sendable () -> String = Benchmark.thermalState,
                           progress: @escaping @Sendable (Phase) -> Void = { _ in }) async -> BenchmarkResult {
        let start = clock()
        var result = BenchmarkResult(date: Date(), context: context, repeatRun: repeatRun, thermalStart: thermal())
        result.screenPixels = screenPixels
        let timing = TimingFileSystem(base, clock: clock)
        let doneBox = Box(0)

        // 1. The real indexer over the whole folder.
        var index: ShootIndex?
        let indexStart = clock()
        do {
            index = try await Indexer.index(folder, using: timing, progress: { p in
                doneBox.set(p.done)
                progress(.indexing(done: p.done, total: p.total))
            })
        } catch is CancellationError {
            result.stopped = true
        } catch {
            result.error = "\(error)"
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

            // 2. The viewer's image loading: screen size, then full size.
            var screen: [Double] = [], full: [Double] = []
            for (i, photo) in loaded.enumerated() {
                if Task.isCancelled { result.stopped = true; break }
                progress(.loading(done: i, total: loaded.count))
                for (size, into) in [(Optional(screenPixels), 0), (nil, 1)] {
                    let t = clock()
                    do {
                        _ = try ImageLoader.load(photo.photo, embeddedJPEGs: photo.embeddedJPEGs, in: index.folder,
                                                 using: base, maxPixelSize: size)
                        if into == 0 { screen.append((clock() - t) * 1000) } else { full.append((clock() - t) * 1000) }
                    } catch {
                        result.loadFailures += 1
                    }
                }
            }
            result.screenLoadMs = Stats(screen)
            result.fullLoadMs = Stats(full)

            // 3. Whole-file read speed on photos the loads didn't touch.
            let used = Set(loaded.map(\.id))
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
        }
        if Task.isCancelled { result.stopped = true }
        result.thermalEnd = thermal()
        result.seconds = clock() - start
        return result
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
