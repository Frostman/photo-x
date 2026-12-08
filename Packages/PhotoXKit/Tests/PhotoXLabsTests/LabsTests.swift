import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PhotoXFiles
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
        #expect(result.rawReadMBps.n == Benchmark.readCount)
        #expect(result.hifJPGReadMBps.n == Benchmark.readCount)
        #expect(result.thermalStart == "nominal" && result.thermalEnd == "nominal")
        #expect(phases.value.contains(.indexing(done: 20, total: 20)))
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
        let result = await Benchmark.run(URL(fileURLWithPath: "/nowhere"), using: MemoryFileSystem(), context: Self.context,
                                         repeatRun: false, screenPixels: 100)
        #expect(result.error != nil)
        #expect(result.indexed == 0)
    }

    @Test func cancelledBenchmarkStopsAndKeepsWhatItHas() async throws {
        let fs = try Self.shoot(30)
        let task = Task { await Benchmark.run(Self.folder, using: fs, context: Self.context, repeatRun: false, screenPixels: 100) }
        task.cancel()
        let result = await task.value
        #expect(result.stopped)
        #expect(result.screenLoadMs.n == 0)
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
