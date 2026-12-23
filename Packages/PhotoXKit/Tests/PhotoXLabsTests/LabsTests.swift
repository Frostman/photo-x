import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotoXFiles
import PhotoXIndexing
@testable import PhotoXLabs
import PhotoXModel
import PhotoXTestSupport

struct LabsTests {
    static let folder = URL(fileURLWithPath: "/card/DCIM/100MSDCF")
    static let context = LabsContext(device: "iPad16,3", system: "27.2", location: "card",
                                     folderName: "Wedding 2026", volumeName: "Untitled")

    static func jpeg(width w: Int, height h: Int) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// `count` ARW + JPG pairs (the JPGs real, 400×300), one sidecar, one
    /// unrelated file.
    static func shoot(_ count: Int) throws -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        let jpg = try jpeg(width: 400, height: 300)
        for i in 1 ... count {
            let stem = String(format: "DSC%05d", i)
            fs.add(folder.appending(path: stem + ".ARW").path, data: Data(repeating: 7, count: 20_000))
            fs.add(folder.appending(path: stem + ".JPG").path, data: jpg)
        }
        fs.add(folder.appending(path: "DSC00002.xmp").path, data: Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="3"/></rdf:RDF></x:xmpmeta>
            """.utf8))
        fs.add(folder.appending(path: "notes.txt").path)
        return fs
    }

    @Test func statsPercentiles() {
        let s = Stats([5, 1, 4, 2, 3])
        #expect(s.n == 5)
        #expect(s.min == 1)
        #expect(s.p50 == 3)
        #expect(s.max == 5)
        #expect(Stats([]).n == 0)
        #expect(Stats([]).max == 0)
    }

    @Test func spreadPicksFirstLastAndEvenlyBetween() {
        #expect(Benchmark.spread(Array(0 ..< 10), count: 3) == [0, 4, 9])
        #expect(Benchmark.spread(Array(0 ..< 2), count: 5) == [0, 1])
        #expect(Benchmark.spread(Array(0 ..< 10), count: 1) == [0])
    }

    @Test func timingFileSystemPassesThroughAndSortsCalls() throws {
        let fs = try Self.shoot(2)
        let timing = TimingFileSystem(fs)
        let names = try timing.names(in: Self.folder)
        #expect(Set(names) == Set(try fs.names(in: Self.folder)))
        _ = try timing.fingerprint(of: Self.folder.appending(path: "DSC00001.ARW"))
        let data = try timing.read(Self.folder.appending(path: "DSC00001.JPG"), offset: 0, length: 100)
        _ = try timing.read(Self.folder.appending(path: "DSC00002.xmp"), offset: 0, length: 1_000_000)
        #expect(data.count == 100)
        #expect(timing.samples(.list).count == 1)
        #expect(timing.samples(.fingerprint).count == 1)
        #expect(timing.samples(.photoRead).map(\.bytes) == [100])
        #expect(timing.samples(.sidecarRead).count == 1)
        #expect(throws: FileSystemError.self) { try timing.read(Self.folder.appending(path: "missing.JPG"), offset: 0, length: 1) }
    }

    @Test func benchmarkRunsTheIndexerAndLoaderReadOnly() async throws {
        let fs = try Self.shoot(20)
        let before = try fs.names(in: Self.folder).sorted()
        let phases = Box<[Benchmark.Phase]>([])
        let result = await Benchmark.run(Self.folder, using: fs, context: Self.context, repeatRun: false,
                                         screenPixels: 200, thermal: { "nominal" },
                                         progress: { p in phases.set(phases.value + [p]) })
        #expect(result.error == nil)
        #expect(!result.stopped)
        #expect(result.photos == 20)
        #expect(result.indexed == 20)
        #expect(result.listMs != nil)
        #expect(result.fingerprintMs.n == 41) // 40 photo files + 1 sidecar
        #expect(result.sidecarReadMs.n == 1)
        #expect(result.photoReadMs.n == 20)   // one header read per photo
        #expect(result.screenLoadMs.n == Benchmark.loadCount)
        #expect(result.fullLoadMs.n == Benchmark.loadCount)
        #expect(result.loadFailures == 0)
        #expect(result.loadReadMs?.n == Benchmark.loadCount)
        #expect(result.screenDecodeMs?.n == Benchmark.loadCount)
        #expect(result.fullDecodeMs?.n == Benchmark.loadCount)
        #expect(result.loadReadMB?.n == Benchmark.loadCount)
        #expect(result.thumbnailDecodeMs != nil && result.thumbnailBandsMs != nil)
        #expect(result.histogramMs?.n == Benchmark.loadCount)
        // RAW: the synthetic ARWs are read, then fail to decode (twice each).
        #expect(result.rawReadMs?.n == Benchmark.rawCount)
        #expect(result.rawFailures == 2 * Benchmark.rawCount)
        #expect(result.rawScreenLoadMs?.n == 0)
        #expect(result.rawUnsupported == 0)
        #expect(result.rawMemoryAfterMB?.n == Benchmark.rawCount)
        #expect(result.rawMemoryBeforeMB != nil && result.memoryPeakMB != nil)
        #if os(iOS)
        #expect((result.memoryLimitMB ?? 0) >= (result.rawMemoryBeforeMB ?? .infinity), "iOS says how much is left")
        #else
        #expect(result.memoryLimitMB == nil, "macOS doesn't say")
        #endif
        #expect(phases.value.contains(.decodingRAW(done: 0, total: Benchmark.rawCount)))
        #expect(result.rawReadMBps.n == Benchmark.readCount)
        #expect(result.hifJPGReadMBps.n == Benchmark.readCount)
        #expect(result.thermalStart == "nominal" && result.thermalEnd == "nominal")
        #expect(phases.value.contains(.indexing(done: 20, total: 20)))
        // The parallel-reads passes: every photo, once per setting, in order.
        #expect(result.parallel?.map(\.inFlight) == Benchmark.compareInFlight)
        #expect(result.parallel?.allSatisfy { $0.photos == 20 } == true)
        #expect(phases.value.contains(.comparing(inFlight: 16, done: 20, total: 20)))
        // Nothing written: the same files, and no write-side call at all.
        #expect(try fs.names(in: Self.folder).sorted() == before)
        #expect(fs.counts.writeSteps.isEmpty)
    }

    @Test func benchmarkOnFewPhotosLoadsWhatThereIs() async throws {
        let fs = try Self.shoot(3)
        let result = await Benchmark.run(Self.folder, using: fs, context: Self.context, repeatRun: true, screenPixels: 100)
        #expect(result.indexed == 3)
        #expect(result.screenLoadMs.n == 3)
        // Every photo was loaded, so none is left for whole-file reads.
        #expect(result.rawReadMBps.n == 0)
        #expect(result.repeatRun)
    }

    @Test func benchmarkReportsAFolderItCantList() async {
        let result = await Benchmark.run(URL(fileURLWithPath: "/Holiday in Lisbon"), using: MemoryFileSystem(), context: Self.context,
                                         repeatRun: false, screenPixels: 100)
        #expect(result.error != nil)
        #expect(result.indexed == 0)
        // Shared without names: the folder's name isn't in the error either.
        #expect(!(result.error ?? "").contains("Lisbon"), "\(result.error ?? "")")
        #expect(!LabsReport.text(result, includeNames: false).contains("Lisbon"))
    }

    @Test func cancelledBenchmarkStopsAndKeepsWhatItHas() async throws {
        let fs = try Self.shoot(30)
        let task = Task { await Benchmark.run(Self.folder, using: fs, context: Self.context, repeatRun: false, screenPixels: 100) }
        task.cancel()
        let result = await task.value
        #expect(result.stopped)
        #expect(result.screenLoadMs.n == 0)
        #expect(result.parallel == nil)
    }

    @Test func aRunCanIndexMoreAtATime() {
        #expect(Benchmark.compareInFlight(setting: 4) == [4, 2, 8, 16, 4])
        #expect(Benchmark.compareInFlight(setting: 8) == [8, 2, 16, 8])
        var result = BenchmarkResult(date: Date(), context: Self.context, repeatRun: false, thermalStart: "nominal")
        result.indexInFlight = 8
        result.parallel = [ParallelRun(inFlight: 8, photos: 200, seconds: 2), ParallelRun(inFlight: 2, photos: 200, seconds: 4)]
        let text = LabsReport.text(result, includeNames: false)
        #expect(text.contains("8 at a time (this run's setting)") && !text.contains("the app's setting"))
    }

    @Test func parallelPassesIndexAtMostCompareCountPhotosSpreadThroughTheShoot() async throws {
        let fs = try Self.shoot(Benchmark.compareCount + 30)
        let index = try await Indexer.index(Self.folder, using: fs)
        let runs = await Benchmark.compare(index, using: fs, clock: { ProcessInfo.processInfo.systemUptime },
                                           progress: { _ in })
        #expect(runs.count == Benchmark.compareInFlight.count)
        #expect(runs.allSatisfy { $0.photos == Benchmark.compareCount })
        // Never more calls at once than photos asked for at a time.
        #expect(runs.allSatisfy { ($0.peakCalls ?? 0) >= 1 && ($0.peakCalls ?? .max) <= $0.inFlight })
        // The subset keeps whole photos: the sidecar of a chosen photo too.
        let subset = SubsetFileSystem(fs, names: ["DSC00002.ARW", "DSC00002.JPG", "DSC00002.xmp"])
        #expect(try subset.names(in: Self.folder).sorted() == ["DSC00002.ARW", "DSC00002.JPG", "DSC00002.xmp"])
        #expect(try subset.read(Self.folder.appending(path: "DSC00001.JPG"), offset: 0, length: 4).count == 4)
        #expect(fs.counts.writeSteps.isEmpty)
    }

    /// Results saved before the read/decode split and the parallel passes
    /// still load (a phone keeps its history across app updates).
    @Test func historySavedBeforeNewFieldsStillLoads() throws {
        let run = BenchmarkResult(date: Date(), context: Self.context, repeatRun: false, thermalStart: "nominal")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(LabsHistory.Contents(runs: [run])))
            as? [String: Any])
        var runs = try #require(json["runs"] as? [[String: Any]])
        for key in ["loadReadMs", "loadReadMB", "screenDecodeMs", "fullDecodeMs", "parallel", "histogramMs",
                    "rawReadMs", "rawScreenLoadMs", "rawFailures"] { runs[0][key] = nil }
        var context = try #require(runs[0]["context"] as? [String: Any])
        context["windows"] = nil
        runs[0]["context"] = context
        json["runs"] = runs
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-labs-\(UUID().uuidString)/labs.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let loaded = LabsHistory(url: url).current.runs
        #expect(loaded.count == 1)
        #expect(loaded.first?.loadReadMs == nil && loaded.first?.parallel == nil)
        #expect(!LabsReport.text(loaded[0], includeNames: false).contains("of which"))
        #expect(!LabsReport.text(loaded[0], includeNames: false).contains("RAW ("))
    }

    @Test func aRunWithOtherWindowsOpenSaysSo() {
        var context = Self.context
        #expect(!LabsReport.text(BenchmarkResult(date: Date(), context: context, repeatRun: false, thermalStart: "nominal"),
                                 includeNames: false).contains("windows open"))
        context.windows = 2
        let text = LabsReport.text(BenchmarkResult(date: Date(), context: context, repeatRun: false, thermalStart: "nominal"),
                                   includeNames: false)
        #expect(text.contains("2 PhotoX windows open"))
    }

    @Test func aDirectRunSaysHowItConnected() throws {
        var context = Self.context
        context.location = "directSMB"
        context.connection = "SMB 3.1.1, encrypted (AES-128-CCM)"
        let text = LabsReport.text(BenchmarkResult(date: Date(), context: context, repeatRun: false, thermalStart: "nominal"),
                                   includeNames: false)
        #expect(text.contains("direct SMB (SMB 3.1.1, encrypted (AES-128-CCM))"))
        // Older records, without it, still load.
        let old = try JSONDecoder().decode(LabsContext.self, from: Data(#"{"device":"iPad16,3","system":"27.2","location":"card","folderName":"A"}"#.utf8))
        #expect(old.connection == nil)
    }

    @Test func historyKeepsNewestFirstCapsAndSurvivesReload() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-labs-\(UUID().uuidString)/labs.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let history = LabsHistory(url: url)
        for i in 0 ..< LabsHistory.cap + 5 {
            history.add(OpenRecord(date: Date(timeIntervalSince1970: Double(i)), context: Self.context, photos: i,
                                   seconds: 1, firstThisLaunch: true, thermalStart: "nominal", thermalEnd: "fair"))
        }
        history.add(BenchmarkResult(date: Date(), context: Self.context, repeatRun: false, thermalStart: "nominal"))
        let reloaded = LabsHistory(url: url).current
        #expect(reloaded.opens.count == LabsHistory.cap)
        #expect(reloaded.opens.first?.photos == LabsHistory.cap + 4)
        #expect(reloaded.runs.count == 1)
        history.clear()
        #expect(LabsHistory(url: url).current == LabsHistory.Contents())
    }

    @Test func folderCheckComparesWithTheLastVolume() {
        let history = LabsHistory(url: nil)
        let a = VolumeIdentity(kind: .volumeUUID, value: "A")
        let b = VolumeIdentity(kind: .volumeUUID, value: "B")
        #expect(history.checkVolume(folderName: "100MSDCF", identity: nil) == .unknown)
        #expect(history.checkVolume(folderName: "100MSDCF", identity: a) == .first)
        #expect(history.checkVolume(folderName: "100MSDCF", identity: a) == .same)
        #expect(history.checkVolume(folderName: "100MSDCF", identity: b) == .changed)
        #expect(history.checkVolume(folderName: "101MSDCF", identity: b) == .first)
    }

    @Test func sharedTextLeavesNamesOutUnlessAsked() {
        var run = BenchmarkResult(date: Date(), context: Self.context, repeatRun: true, thermalStart: "nominal")
        run.thermalEnd = "fair"
        run.indexed = 10
        run.photos = 10
        run.indexSeconds = 2
        run.rawReadMBps = Stats([80, 90, 100])
        let plain = LabsReport.text(run, includeNames: false)
        #expect(!plain.contains("Wedding"))
        #expect(!plain.contains("Untitled"))
        #expect(plain.contains("iPad16,3"))
        #expect(plain.contains("card or drive"))
        #expect(plain.contains("5.0 photos/s"))
        #expect(plain.contains("RAW median 90.0 MB/s, slowest 80.0 MB/s (3)"))
        #expect(plain.contains("repeat run"))
        #expect(!plain.contains("of which"))
        #expect(!plain.contains("RAW ("), "no RAW section in a result without one")
        run.screenLoadMs = Stats([210, 230])
        run.loadReadMs = Stats([200, 220])
        run.loadReadMB = Stats([12.5])
        run.screenDecodeMs = Stats([10])
        run.fullDecodeMs = Stats([30])
        run.parallel = [ParallelRun(inFlight: 4, photos: 200, seconds: 4), ParallelRun(inFlight: 16, photos: 200, seconds: 1, peakCalls: 6),
                        ParallelRun(inFlight: 4, photos: 200, seconds: 3.9)]
        run.thumbnailDecodeMs = Stats([0.07, 0.08])
        run.thumbnailBandsMs = Stats([0.03])
        run.histogramMs = Stats([4, 5])
        run.rawWarmUpMs = 1850
        run.rawReadMs = Stats([300])
        run.rawReadMB = Stats([51.2])
        run.rawScreenDecodeMs = Stats([420])
        run.rawFullDecodeMs = Stats([2100])
        run.rawScreenLoadMs = Stats([720])
        run.rawFullLoadMs = Stats([2400])
        run.rawFullMemoryMB = Stats([380, 410])
        run.rawMemoryBeforeMB = 150
        run.rawMemoryAfterMB = Stats([300, 310])
        run.rawMemoryClearedMB = 160
        run.memoryPeakMB = 1200
        run.memoryLimitMB = 6144
        run.rawFailures = 1
        run.rawUnsupported = 0
        let split = LabsReport.text(run, includeNames: false)
        #expect(split.contains("Details histogram (screen-size image) median 5.0 ms"), "\(split)")
        #expect(split.contains("RAW (Show RAW, decoded by Core Image):"))
        #expect(split.contains("Core Image start-up (first RAW decode since launch) 1850 ms"))
        #expect(split.contains("of which reading the ARW median 300 ms"))
        #expect(split.contains("51.2 MB median"))
        #expect(split.contains("of which decoding at full size median 2100 ms"))
        #expect(split.contains("  app memory: iOS limit 6144 MB; before RAW 150 MB; with a full-size RAW held median 410 MB, "
            + "max 410 MB; after letting go of it median 310 MB, max 310 MB; after clearing Core Image's caches 160 MB; "
            + "most since launch 1200 MB"), "\(split)")
        #expect(split.contains("  failed: 1"))
        #expect(!split.contains("camera not supported"))
        #expect(split.contains("Grid thumbnails: decode median 0.08 ms"), "\(split)")
        #expect(split.contains("black-band removal median 0.03 ms"))
        #expect(split.contains("of which reading the file median 220 ms"), "\(split)")
        #expect(split.contains("12.5 MB median"))
        #expect(split.contains("of which decoding at screen size median 10.0 ms"))
        #expect(split.contains("Indexing 200 photos again"))
        #expect(split.contains("  4 at a time (the app's setting): 4.0 s, 50.0 photos/s"))
        #expect(split.contains("  16 at a time: 1.0 s, 200 photos/s; at most 6 file calls at once"))
        #expect(split.contains("  4 at a time again (the app's setting): 3.9 s, 51.3 photos/s"))
        #expect(!plain.lowercased().contains("preview"))
        #expect(LabsReport.f(0.04) == "0.04")
        #expect(LabsReport.f(12.34) == "12.3")
        #expect(LabsReport.f(2181.4) == "2181")
        let named = LabsReport.text(run, includeNames: true)
        #expect(named.contains("“Wedding 2026” on “Untitled”"))

        let open = OpenRecord(date: Date(), context: Self.context, photos: 300, seconds: 4, firstThisLaunch: true,
                              thermalStart: "nominal", thermalEnd: "nominal")
        let all = LabsReport.text(LabsHistory.Contents(runs: [run], opens: [open]), includeNames: false)
        #expect(all.contains("Benchmark") && all.contains("Folder open"))
        #expect(all.contains("75.0 photos/s"))
        #expect(!all.contains("Wedding"))
    }
}

/// The RAW stage on real ARWs from the local `sample/` shoot (read-only);
/// skipped without it.
struct BenchmarkRawTests {
    static let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "sample")
    static let hasSample = FileManager.default.fileExists(atPath: sample.appending(path: "DSC08866.ARW").path)

    @Test(.enabled(if: hasSample, "needs the local sample/ shoot"))
    func decodesRealARWsAtBothSizes() async throws {
        let names: Set = ["DSC04176.ARW", "DSC04176.HIF", "DSC08866.ARW", "DSC08866.HIF"]
        let fs = SubsetFileSystem(LocalFileSystem(), names: names)
        let index = try await Indexer.index(Self.sample, using: fs)
        #expect(index.photos.count == 2)
        let phases = Box<[Benchmark.Phase]>([])
        var result = BenchmarkResult(date: Date(), context: LabsTests.context, repeatRun: false, thermalStart: "")
        Benchmark.rawLoads(index.photos, in: Self.sample, using: fs, screenPixels: 1200,
                           clock: { ProcessInfo.processInfo.systemUptime },
                           progress: { p in phases.set(phases.value + [p]) })
            .apply(to: &result)
        #expect(result.rawFailures == 0)
        #expect(result.rawUnsupported == 0)
        #expect(result.rawReadMs?.n == 2)
        #expect((result.rawReadMB?.min ?? 0) > 10, "whole ARWs read")
        #expect(result.rawScreenDecodeMs?.n == 2)
        #expect(result.rawFullDecodeMs?.n == 2)
        #expect(result.rawScreenLoadMs?.n == 2 && result.rawFullLoadMs?.n == 2)
        #expect(result.rawFullMemoryMB?.n == 2)
        #expect(result.rawMemoryAfterMB?.n == 2)
        #expect(result.rawMemoryBeforeMB != nil && result.rawMemoryClearedMB != nil)
        #expect((result.memoryPeakMB ?? 0) >= (result.rawFullMemoryMB?.max ?? .infinity), "the peak covers a held RAW")
        #expect(phases.value == [.decodingRAW(done: 0, total: 2), .decodingRAW(done: 1, total: 2)])
    }
}
