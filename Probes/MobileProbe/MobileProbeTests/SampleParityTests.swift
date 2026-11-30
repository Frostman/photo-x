import XCTest
@testable import PhotoXProbe

/// Runs the probe's native Sony parser and the whole benchmark runner
/// against the repo's local `sample/` shoot from inside the iOS simulator
/// (which can read host paths), checked against `just probe-golden`
/// output. Skips when `sample/` or the golden file is absent.
/// Read-only: nothing is written next to the photos.
final class SampleParityTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // MobileProbeTests
        .deletingLastPathComponent()   // MobileProbe
        .deletingLastPathComponent()   // Probes
        .deletingLastPathComponent()   // repo root
    private static let sample = repo.appending(path: "sample")
    private static let goldenURL = repo.appending(path: "build/probe/golden/golden.json")

    private func fixtures() throws -> (Golden, [URL]) {
        guard let golden = Golden.load(from: Self.goldenURL) else {
            throw XCTSkip("no golden.json; run: just probe-golden")
        }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Self.sample, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            throw XCTSkip("no sample/ in the repo")
        }
        return (golden, urls.sorted { $0.path < $1.path })
    }

    func testNativeParserMatchesExiftoolOnSample() throws {
        let (golden, urls) = try fixtures()
        var previews = MetadataComparison(), arws = MetadataComparison()
        for url in urls {
            switch url.pathExtension.lowercased() {
            case "hif":
                let exif = try XCTUnwrap(try HEIFEmbeddedThumbnail.extract(from: url)?.exifBytes, url.lastPathComponent)
                previews.compare(file: url.lastPathComponent, parsed: SonyMakerNote.parse(tiff: exif) ?? [:], golden: golden)
            case "jpg":
                let exif = try XCTUnwrap(try JPEGEmbeddedThumbnail.extract(from: url)?.exifBytes, url.lastPathComponent)
                previews.compare(file: url.lastPathComponent, parsed: SonyMakerNote.parse(tiff: exif) ?? [:], golden: golden)
            case "arw":
                let handle = try FileHandle(forReadingFrom: url)
                let header = try XCTUnwrap(try handle.read(upToCount: BenchmarkRunner.headerBytes))
                try handle.close()
                arws.compare(file: url.lastPathComponent, parsed: SonyMakerNote.parse(tiff: header) ?? [:], golden: golden)
            default:
                continue
            }
        }
        print("PROBE-PARITY previews: files=\(previews.filesCompared) values=\(previews.valuesChecked) mismatches=\(previews.mismatchesByTag)")
        print("PROBE-PARITY arw: files=\(arws.filesCompared) values=\(arws.valuesChecked) mismatches=\(arws.mismatchesByTag)")
        XCTAssertGreaterThan(previews.valuesChecked, 1000)
        XCTAssertGreaterThan(arws.valuesChecked, 1000)
        XCTAssertEqual(previews.mismatchesByTag, [:])
        XCTAssertEqual(arws.mismatchesByTag, [:])
    }

    func testBenchmarkRunnerOnSample() throws {
        let (golden, _) = try fixtures()
        let runner = BenchmarkRunner(folder: Self.sample, folderHash: "test", golden: golden) { _ in }
        let r = runner.run()
        let report = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        print("PROBE-RUN \(report)")
        XCTAssertEqual(r.errors, [])
        XCTAssertEqual(r.errorCount, 0)
        XCTAssertEqual(r.noCacheFailures, 0)
        XCTAssertEqual(r.listing?.entries, 61)
        XCTAssertEqual(r.metadataHIFJPG?.mismatches, 0)
        XCTAssertEqual(r.metadataHIFJPG?.filesWithoutGolden, 0)
        XCTAssertEqual(r.metadataARW?.mismatches, 0)
        XCTAssertEqual(r.xmp?.compared, r.xmp?.files)
        XCTAssertEqual(r.xmp?.mismatches, 0)
        XCTAssertEqual(r.xmp?.missing, 0)
        XCTAssertEqual(r.xmp?.emptyWhereGoldenHasValue, 0)
        XCTAssertNotNil(r.reads?.fullHIFJPG)
        XCTAssertGreaterThan(r.index?.thumbDecodeMs.n ?? 0, 0)
        XCTAssertEqual(r.index?.noThumbnail, 0)
        XCTAssertEqual(r.index?.noExif, 0)
        XCTAssertNotNil(r.reads?.fullARW)
        XCTAssertFalse(r.cancelled)
        XCTAssertEqual(Set(r.parallelReads?.filesPerSecond.keys.map { $0 } ?? []), ["1", "4", "8", "1-again"])
        XCTAssertNotNil(r.listingMethods)
    }

    /// Close sets the flag; the runner must stop at the next check and
    /// report a partial, cancelled result.
    func testCancelStopsTheRunEarly() throws {
        let (golden, _) = try fixtures()
        let cancel = CancelFlag()
        cancel.set()
        let r = BenchmarkRunner(folder: Self.sample, folderHash: "test", golden: golden, cancel: cancel) { _ in }.run()
        XCTAssertTrue(r.cancelled)
        XCTAssertNil(r.listing, "a stopped run must not even list the folder")
        XCTAssertNil(r.index)
        XCTAssertNil(r.reads)
    }

    func testErrorDescriptionsCarryUnderlyingCodesButNoText() {
        let inner = NSError(domain: "Inner", code: 7, userInfo: [NSLocalizedDescriptionKey: "/private/secret/path"])
        let outer = NSError(domain: "Outer", code: -2001, userInfo: [NSUnderlyingErrorKey: inner])
        let d = FolderStore.describe(outer)
        XCTAssertEqual(d, "Outer -2001 ← Inner 7")
        XCTAssertFalse(d.contains("/"))
    }
}
