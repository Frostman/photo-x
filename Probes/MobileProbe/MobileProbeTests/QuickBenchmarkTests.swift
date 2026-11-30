import XCTest
@testable import PhotoXProbe

/// The one-click benchmark's own steps on the repo's `sample/` (the
/// simulator can read host paths): the sample check must match the golden
/// data exactly, and every kind must decode and upload. Timings are only
/// printed. Skips without `sample/` or golden data.
final class QuickBenchmarkTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let sample = repo.appending(path: "sample")
    private static let goldenURL = repo.appending(path: "build/probe/golden/golden.json")

    func testSampleCheckAndPipelineOnSample() async throws {
        guard let golden = Golden.load(from: Self.goldenURL) else { throw XCTSkip("no golden.json; run: just probe-golden") }
        guard FileManager.default.fileExists(atPath: Self.sample.path) else { throw XCTSkip("no sample/") }

        let (check, urls) = try QuickBenchmark.sampleCheck(folder: Self.sample, golden: golden)
        print("QUICK-BENCH sample \(check.fingerprint) files \(check.files)")
        XCTAssertEqual(check.missingFromGolden, 0)
        XCTAssertEqual(check.notInGolden, 0)
        XCTAssertEqual(check.fingerprint.count, 12)

        let rows = await QuickBenchmark.pipeline(urls, cancel: CancelFlag(), progress: { _ in })
        XCTAssertEqual(rows.map(\.kind), ["HIF", "JPG", "RAW"])
        for row in rows {
            print("QUICK-BENCH \(row.kind) ×\(row.files) \(row.pixels ?? "?") [\(row.layout ?? "?")] decode \(row.decodeMs.p50) upload \(row.uploadMs.p50)")
            XCTAssertEqual(row.errors, 0, row.kind)
            XCTAssertEqual(row.files, min(QuickBenchmark.pipelineCounts[row.kind] ?? 0,
                                          urls.filter { QuickBenchmark.kind(of: $0) == row.kind }.count), row.kind)
        }

        let raw = await QuickBenchmark.rawComparison(urls, cancel: CancelFlag(), progress: { _ in })
        XCTAssertEqual(raw.map(\.output), [.rgb10P3, .bgra8SRGB])
        for row in raw {
            print("QUICK-BENCH RAW A/B \(row.output.rawValue) [\(row.layout ?? "?")] decode \(row.decodeMs.p50) upload \(row.uploadMs.p50)")
            XCTAssertEqual(row.errors, 0, row.output.rawValue)
            XCTAssertEqual(row.decodeMs.n, rows.first { $0.kind == "RAW" }?.files, row.output.rawValue)
        }
    }
}
