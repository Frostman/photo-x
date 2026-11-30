import Foundation
import ImageIO

/// p50 / p95 / max / total over a set of samples (milliseconds or MB/s).
struct Stats: Codable, Sendable {
    var n: Int
    var p50: Double
    var p95: Double
    var max: Double
    var total: Double

    init(_ samples: [Double]) {
        let s = samples.sorted()
        n = s.count
        func pct(_ p: Double) -> Double {
            guard !s.isEmpty else { return 0 }
            return s[Swift.min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
        }
        p50 = Self.r(pct(0.5))
        p95 = Self.r(pct(0.95))
        max = Self.r(s.last ?? 0)
        total = Self.r(s.reduce(0, +))
    }

    private static func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}

/// Everything tests 3–7 measure on one folder. Contains no file or folder
/// names: counts, sizes, timings, tag names and hashes only.
struct RunResult: Codable, Sendable {
    struct Listing: Codable, Sendable {
        var ms: Double
        var files: Int
        var entries: Int
        var arw: Int
        var hif: Int
        var jpg: Int
        var xmp: Int
        /// ARW files with no HIF/JPG partner (not indexed, like the Mac app).
        var rawOnly: Int
    }

    struct IndexPass: Codable, Sendable {
        /// 256 KB header read + locating the thumbnail / Exif items in it
        /// (plus any extra read for items past the window).
        var readAndLocateMs: Stats
        /// Native Sony maker-note + basic EXIF parse.
        var parseMs: Stats
        /// Embedded thumbnail: image source creation + full pixel decode.
        var thumbDecodeMs: Stats
        /// Read + parse + thumbnail decode, excluding the golden comparison.
        var perFileMs: Stats
        var filesPerSecond: Double
        var thumbnailPixels: String?
        var noThumbnail: Int
        var noExif: Int
    }

    struct Reads: Codable, Sendable {
        /// First 256 KB of RAW files nothing else in the run has touched.
        var partial256KB: Stats?
        var partial256KBMBps: Stats?
        /// Whole RAW files nothing else in the run has touched.
        var fullARW: Stats?
        var fullARWMBps: Stats?
        /// Whole HIF/JPG files; their first 256 KB was read in the index pass.
        var fullHIFJPG: Stats?
        var fullHIFJPGMBps: Stats?
        /// Why a section is missing (e.g. too few RAW files).
        var notes: [String] = []
    }

    struct Comparison: Codable, Sendable {
        var files: Int
        var filesWithoutGolden: Int
        var valuesChecked: Int
        var mismatches: Int
        var mismatchesByTag: [String: Int]
        var notProduced: [String]
    }

    struct XMP: Codable, Sendable {
        var files: Int
        var readMs: Stats
        var compared: Int
        var mismatches: Int
        /// Sidecar listed but gone by the time it was read.
        var missing: Int
        /// Reader returned an empty result where the golden has a value:
        /// unreadable or unparsable sidecar.
        var emptyWhereGoldenHasValue: Int
    }

    /// T3b: warm listing time per method, best of 3 (ms).
    struct ListingMethods: Codable, Sendable {
        var namesOnlyMs: Double
        var urlsWithKeysMs: Double
        var enumeratorMs: Double
        var posixReaddirMs: Double
    }

    /// T4b: header reads (256 KB, uncached) of every HIF/JPG at a given
    /// number of reads in flight.
    struct ParallelReads: Codable, Sendable {
        var files: Int
        /// In-flight reads → files per second.
        var filesPerSecond: [String: Double]
    }

    var folderHash: String
    var volume: VolumeIdentity
    /// 1 = first run since launch. Later runs on the same mounted volume
    /// may be partly cache-warm; replug the card for cold numbers.
    var runNumber: Int
    /// True if the app left the foreground during the run: timings are
    /// then polluted by suspension.
    var interrupted = false
    /// True if the run was stopped (Close / cancel) before finishing.
    var cancelled = false
    var startedAt: Date
    var seconds: Double
    var listing: Listing?
    var listingMethods: ListingMethods?
    var index: IndexPass?
    var parallelReads: ParallelReads?
    var reads: Reads?
    var metadataHIFJPG: Comparison?
    var metadataARW: Comparison?
    var xmp: XMP?
    /// Files where F_NOCACHE could not be set (their reads may be cached).
    var noCacheFailures = 0
    /// First 20 errors; `errorCount` has the total.
    var errors: [String] = []
    var errorCount = 0

    mutating func error(_ message: String) {
        errorCount += 1
        if errors.count < 20 { errors.append(message) }
    }
}

/// Runs tests 3–7 against one folder. Read-only: every file is opened for
/// reading only, and nothing is written next to the photos.
struct BenchmarkRunner: Sendable {
    let folder: URL
    let folderHash: String
    let golden: Golden?
    var runNumber = 1
    var cancel = CancelFlag()
    let progress: @Sendable (String) -> Void

    static let headerBytes = 256 * 1024
    /// Caps keep a run to a couple of minutes even over USB 2.
    static let maxIndexFiles = 600
    static let partialARW = 20
    static let fullARW = 10
    static let fullHIFJPG = 10
    /// Largest single HEIF item (thumbnail / Exif) read past the header.
    static let maxItemBytes = 8 * 1024 * 1024
    static let fullReadChunk = 8 * 1024 * 1024

    private struct Entries {
        var all: [PhotoEntry]
        var xmpStems: Set<String>
        var arw = 0, hif = 0, jpg = 0, xmp = 0, files = 0, rawOnly = 0
    }

    func run() -> RunResult {
        let clock = ContinuousClock()
        let start = clock.now
        let volume: VolumeIdentity = cancel.isSet ? VolumeIdentity() : .of(folder)
        var result = RunResult(folderHash: folderHash, volume: volume, runNumber: runNumber,
                               startedAt: .now, seconds: 0)
        func stopped() -> Bool {
            guard cancel.isSet else { return false }
            result.cancelled = true
            result.seconds = (seconds(clock.now - start) * 10).rounded() / 10
            return true
        }

        if stopped() { return result }
        // ── Test 3: listing (the first directory read of the run) ──
        progress("Listing folder…")
        let listed: Entries
        let listStart = clock.now
        do {
            listed = try list()
        } catch {
            result.error("listing: \(FolderStore.describe(error))")
            return result
        }
        result.listing = .init(ms: ms(clock.now - listStart), files: listed.files, entries: listed.all.count,
                               arw: listed.arw, hif: listed.hif, jpg: listed.jpg, xmp: listed.xmp,
                               rawOnly: listed.rawOnly)
        if stopped() { return result }

        // ── Tests 5 + 7: one header read per HIF/JPG → metadata + thumbnail ──
        let previews = Array(listed.all.map(\.previewURL).prefix(Self.maxIndexFiles))
        var readMs: [Double] = [], parse: [Double] = [], decode: [Double] = [], perFile: [Double] = []
        var noThumb = 0, noExif = 0
        var thumbPixels: String?
        var compare = MetadataComparison()
        var activeSeconds = 0.0
        for (i, url) in previews.enumerated() {
            if stopped() { return result }
            if i % 10 == 0 { progress("Index pass \(i)/\(previews.count)…") }
            autoreleasepool {
                let t0 = clock.now
                guard let item = readPreviewHeader(url, noCacheFailures: &result.noCacheFailures) else {
                    result.error("index: unreadable HIF/JPG #\(i)")
                    return
                }
                let tRead = ms(clock.now - t0)
                readMs.append(tRead)

                var tParse = 0.0
                var parsed: [String: MetaValue]?
                if let exif = item.exif {
                    let t1 = clock.now
                    parsed = SonyMakerNote.parse(tiff: exif) ?? [:]
                    _ = TIFFEXIFParser.parse(exif)
                    tParse = ms(clock.now - t1)
                    parse.append(tParse)
                } else {
                    noExif += 1
                }

                var tDecode = 0.0
                if let jpeg = item.jpeg {
                    let t2 = clock.now
                    // ShouldCacheImmediately forces the pixel decode now,
                    // as the Mac app's thumbnail loader does.
                    let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                    if let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
                       let img = CGImageSourceCreateImageAtIndex(src, 0, opts) {
                        tDecode = ms(clock.now - t2)
                        decode.append(tDecode)
                        if thumbPixels == nil { thumbPixels = "\(img.width)x\(img.height)" }
                    } else {
                        noThumb += 1
                    }
                } else {
                    noThumb += 1
                }
                let fileMs = tRead + tParse + tDecode
                perFile.append(fileMs)
                activeSeconds += fileMs / 1000

                // Golden comparison is outside the timed work.
                if let parsed { compare.compare(file: url.lastPathComponent, parsed: parsed, golden: golden) }
            }
        }
        result.index = .init(readAndLocateMs: Stats(readMs), parseMs: Stats(parse), thumbDecodeMs: Stats(decode),
                             perFileMs: Stats(perFile),
                             filesPerSecond: activeSeconds > 0 ? (Double(perFile.count) / activeSeconds * 10).rounded() / 10 : 0,
                             thumbnailPixels: thumbPixels, noThumbnail: noThumb, noExif: noExif)
        result.metadataHIFJPG = summary(compare)

        // ── Test 4b: the same header reads with several in flight ──
        // ×1 again at the end is a control: if it matches the first ×1, the
        // order of passes (cache warm-up) isn't distorting the comparison.
        var rates: [String: Double] = [:]
        for (key, depth) in [("1", 1), ("4", 4), ("8", 8), ("1-again", 1)] {
            if stopped() { return result }
            progress("Parallel header reads ×\(depth)…")
            if let r = parallelHeaderReads(previews, depth: depth, into: &result) {
                rates[key] = r
            }
        }
        if stopped() { return result }
        if !rates.isEmpty { result.parallelReads = .init(files: previews.count, filesPerSecond: rates) }

        // ── Test 4: reads on RAW files nothing has touched yet (cold) ──
        let arws = listed.all.compactMap(\.rawURL)
        var reads = RunResult.Reads()
        var partialMs: [Double] = [], partialRate: [Double] = []
        var arwCompare = MetadataComparison()
        for (i, url) in arws.prefix(Self.partialARW).enumerated() {
            if stopped() { return result }
            progress("Partial reads \(i)/\(min(arws.count, Self.partialARW))…")
            autoreleasepool {
                let t = clock.now
                guard let data = readPrefix(url, Self.headerBytes, noCacheFailures: &result.noCacheFailures) else {
                    result.error("partial read failed #\(i)")
                    return
                }
                let d = ms(clock.now - t)
                partialMs.append(d)
                partialRate.append(mbps(data.count, d))
                arwCompare.compare(file: url.lastPathComponent, parsed: SonyMakerNote.parse(tiff: data) ?? [:],
                                   golden: golden)
            }
        }
        if !partialMs.isEmpty {
            reads.partial256KB = Stats(partialMs)
            reads.partial256KBMBps = Stats(partialRate)
            result.metadataARW = summary(arwCompare)
        }

        let fullRaw = Array(arws.dropFirst(Self.partialARW).prefix(Self.fullARW))
        if fullRaw.isEmpty {
            reads.notes.append("no full RAW reads: \(arws.count) RAW files, the first \(Self.partialARW) are used for partial reads")
        }
        if stopped() { return result }
        let raw = fullReads(fullRaw, label: "RAW", into: &result)
        if !raw.ms.isEmpty { reads.fullARW = Stats(raw.ms); reads.fullARWMBps = Stats(raw.rate) }
        if stopped() { return result }
        let hifjpg = fullReads(Array(previews.suffix(Self.fullHIFJPG)), label: "HIF/JPG", into: &result)
        if !hifjpg.ms.isEmpty { reads.fullHIFJPG = Stats(hifjpg.ms); reads.fullHIFJPGMBps = Stats(hifjpg.rate) }
        result.reads = reads

        // ── Test 6: XMP sidecars ──
        let withXMP = listed.all.filter { listed.xmpStems.contains($0.stem) }
        var xmpMs: [Double] = []
        var compared = 0, mismatches = 0, missing = 0, emptyBad = 0
        for (i, entry) in withXMP.enumerated() {
            if stopped() { return result }
            if i % 10 == 0 { progress("XMP \(i)/\(withXMP.count)…") }
            autoreleasepool {
                let t = clock.now
                let sidecar = XMPSidecarReader.read(for: entry)
                xmpMs.append(ms(clock.now - t))
                guard let sidecar else { missing += 1; return }
                guard let g = golden?.xmp[entry.stem] else { return }
                if sidecar == .empty, g.rating != nil || g.label != nil {
                    emptyBad += 1
                    return
                }
                compared += 1
                if g.rating != sidecar.rating || g.label != sidecar.label { mismatches += 1 }
            }
        }
        result.xmp = .init(files: withXMP.count, readMs: Stats(xmpMs), compared: compared,
                           mismatches: mismatches, missing: missing, emptyWhereGoldenHasValue: emptyBad)

        // ── Test 3b: listing methods, warm (the folder was listed above) ──
        if stopped() { return result }
        progress("Listing methods…")
        let methods = listingMethods()
        if stopped() { return result }
        result.listingMethods = methods

        result.seconds = (seconds(clock.now - start) * 10).rounded() / 10
        return result
    }

    // MARK: - Helpers

    private func list() throws -> Entries {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var raw: [String: URL] = [:], hif: [String: URL] = [:], jpg: [String: URL] = [:]
        var xmp: Set<String> = []
        var files = 0
        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            files += 1
            let stem = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "arw": raw[stem] = url
            case "hif", "heif", "heic": hif[stem] = url
            case "jpg", "jpeg": jpg[stem] = url
            case "xmp": xmp.insert(stem)
            default: break
            }
        }
        let stems = Set(raw.keys).union(hif.keys).union(jpg.keys).sorted()
        var rawOnly = 0
        let entries: [PhotoEntry] = stems.compactMap { stem in
            guard let preview = hif[stem] ?? jpg[stem] else { rawOnly += 1; return nil }
            return PhotoEntry(rawURL: raw[stem], previewURL: preview, stem: stem)
        }
        return Entries(all: entries, xmpStems: xmp, arw: raw.count, hif: hif.count, jpg: jpg.count,
                       xmp: xmp.count, files: files, rawOnly: rawOnly)
    }

    /// One 256 KB read, then the thumbnail JPEG and Exif TIFF block from it
    /// (an extra read only when an item sits past the window).
    private func readPreviewHeader(_ url: URL, noCacheFailures: inout Int) -> (jpeg: Data?, exif: Data?)? {
        guard let handle = Self.uncachedHandle(url, noCacheFailures: &noCacheFailures) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: Self.headerBytes), !header.isEmpty else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" {
            let x = JPEGEmbeddedThumbnail.parse(header: header)
            return (x?.jpeg, x?.exifBytes)
        }
        func slice(_ loc: HEIFEmbeddedThumbnail.ItemLocation?) -> Data? {
            guard let loc, loc.offset >= 0, loc.length > 0, loc.length <= Self.maxItemBytes else { return nil }
            if loc.offset + loc.length <= header.count {
                return header.subdata(in: loc.offset ..< loc.offset + loc.length)
            }
            guard (try? handle.seek(toOffset: UInt64(loc.offset))) != nil else { return nil }
            return try? handle.read(upToCount: loc.length)
        }
        let jpeg = slice(HEIFEmbeddedThumbnail.locateJPEGThumbnail(in: header))
        // HEIF Exif item: 4-byte big-endian offset to the TIFF header,
        // counted from byte 4.
        var exif: Data?
        if let item = slice(HEIFEmbeddedThumbnail.locateExifItem(in: header)), item.count >= 4 {
            let b = item.startIndex
            let skip = Int(UInt32(item[b]) << 24 | UInt32(item[b + 1]) << 16 | UInt32(item[b + 2]) << 8 | UInt32(item[b + 3]))
            if 4 + skip < item.count { exif = item.subdata(in: (b + 4 + skip) ..< item.endIndex) }
        }
        return (jpeg, exif)
    }

    private func readPrefix(_ url: URL, _ count: Int, noCacheFailures: inout Int) -> Data? {
        guard let handle = Self.uncachedHandle(url, noCacheFailures: &noCacheFailures) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    /// Whole-file reads with POSIX read(2) into one reused buffer, so
    /// allocation and page faults stay out of the MB/s figure.
    private func fullReads(_ urls: [URL], label: String, into result: inout RunResult) -> (ms: [Double], rate: [Double]) {
        guard !urls.isEmpty else { return ([], []) }
        let clock = ContinuousClock()
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.fullReadChunk, alignment: 16 * 1024)
        defer { buffer.deallocate() }
        var msOut: [Double] = [], rate: [Double] = []
        for (i, url) in urls.enumerated() {
            if cancel.isSet { break }
            progress("Full reads (\(label)) \(i)/\(urls.count)…")
            let t = clock.now
            let fd = open(url.path, O_RDONLY)
            guard fd >= 0 else {
                result.error("full read open failed (\(label)) #\(i): errno \(errno)")
                continue
            }
            if fcntl(fd, F_NOCACHE, 1) == -1 { result.noCacheFailures += 1 }
            var bytes = 0
            var failed = false
            while true {
                if cancel.isSet { failed = true; break }
                let n = read(fd, buffer, Self.fullReadChunk)
                if n > 0 { bytes += n; continue }
                if n < 0 { failed = true; result.error("full read failed (\(label)) #\(i): errno \(errno)") }
                // n == 0: end of file
                break
            }
            close(fd)
            guard !failed else { continue }
            let d = ms(clock.now - t)
            msOut.append(d)
            rate.append(mbps(bytes, d))
        }
        return (msOut, rate)
    }

    /// Reads the first 256 KB of every file with `depth` reads in flight
    /// (uncached) and returns files per second for the whole batch.
    private func parallelHeaderReads(_ urls: [URL], depth: Int, into result: inout RunResult) -> Double? {
        guard !urls.isEmpty else { return nil }
        let noCache = Counter(), openFailed = Counter(), readFailed = Counter(), readOK = Counter()
        let queue = DispatchQueue(label: "probe.parallel", qos: .userInitiated, attributes: .concurrent)
        let gate = DispatchSemaphore(value: depth)
        let group = DispatchGroup()
        let clock = ContinuousClock()
        let t = clock.now
        for url in urls {
            if cancel.isSet { break }
            gate.wait()
            group.enter()
            queue.async {
                defer { gate.signal(); group.leave() }
                autoreleasepool {
                    let fd = open(url.path, O_RDONLY)
                    guard fd >= 0 else { openFailed.add(); return }
                    if fcntl(fd, F_NOCACHE, 1) == -1 { noCache.add() }
                    let buf = UnsafeMutableRawPointer.allocate(byteCount: Self.headerBytes, alignment: 16 * 1024)
                    if read(fd, buf, Self.headerBytes) > 0 { readOK.add() } else { readFailed.add() }
                    buf.deallocate()
                    close(fd)
                }
            }
        }
        group.wait()
        let secs = seconds(clock.now - t)
        result.noCacheFailures += noCache.value
        if openFailed.value > 0 { result.error("parallel ×\(depth): \(openFailed.value) files failed to open") }
        if readFailed.value > 0 { result.error("parallel ×\(depth): \(readFailed.value) reads failed") }
        // A cancelled or failing pass isn't a valid rate.
        guard !cancel.isSet, readOK.value > 0, secs > 0 else { return nil }
        return (Double(readOK.value) / secs).rounded()
    }

    /// Four ways to list the folder, warm, best of 3 each.
    private func listingMethods() -> RunResult.ListingMethods {
        let clock = ContinuousClock()
        func best(_ body: () -> Void) -> Double {
            var times: [Double] = []
            for _ in 0 ..< 3 where !cancel.isSet {
                let t = clock.now
                autoreleasepool { body() }
                times.append(ms(clock.now - t))
            }
            return times.min().map { ($0 * 100).rounded() / 100 } ?? 0
        }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        return .init(
            namesOnlyMs: best { _ = try? fm.contentsOfDirectory(atPath: folder.path) },
            urlsWithKeysMs: best {
                let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles])) ?? []
                for u in urls { _ = try? u.resourceValues(forKeys: Set(keys)) }
            },
            enumeratorMs: best {
                let e = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                                      options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
                while let u = e?.nextObject() as? URL { _ = try? u.resourceValues(forKeys: Set(keys)) }
            },
            posixReaddirMs: best {
                guard let dir = opendir(folder.path) else { return }
                while readdir(dir) != nil {}
                closedir(dir)
            })
    }

    /// Read-only handle with new reads kept out of the file cache
    /// (F_NOCACHE). Pages already cached (e.g. by the Files picker) may
    /// still be served from RAM; run 1 after a replug is the cold number.
    static func uncachedHandle(_ url: URL, noCacheFailures: inout Int) -> FileHandle? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        if fcntl(handle.fileDescriptor, F_NOCACHE, 1) == -1 { noCacheFailures += 1 }
        return handle
    }

    private func summary(_ c: MetadataComparison) -> RunResult.Comparison {
        .init(files: c.filesCompared, filesWithoutGolden: c.filesWithoutGolden, valuesChecked: c.valuesChecked,
              mismatches: c.mismatches, mismatchesByTag: c.mismatchesByTag, notProduced: c.notProduced.sorted())
    }
}

/// Thread-safe counter for work done on a concurrent queue.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

func ms(_ d: Duration) -> Double {
    let (s, atto) = d.components
    return Double(s) * 1000 + Double(atto) / 1e15
}

func seconds(_ d: Duration) -> Double { ms(d) / 1000 }

func mbps(_ bytes: Int, _ milliseconds: Double) -> Double {
    milliseconds > 0 ? Double(bytes) / 1e6 / (milliseconds / 1000) : 0
}
