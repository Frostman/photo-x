import XCTest
@testable import PhotoXProbe

/// Runs the upload comparison on one HIF and one JPG from `sample/`: every
/// path must decode and upload, and give the same pixels as today's path
/// (within rounding). Timings are only printed; the device run is the
/// source of truth for them.
final class UploadComparisonTests: XCTestCase {
    private static let sample = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "sample")

    func testHIF() throws { try check(ext: "hif") }
    func testJPG() throws { try check(ext: "jpg") }

    private func check(ext: String) throws {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: Self.sample.path),
              let file = names.sorted().first(where: { $0.lowercased().hasSuffix("." + ext) }) else {
            throw XCTSkip("no .\(ext) in sample/")
        }
        let r = UploadComparison.run(url: Self.sample.appending(path: file),
                                     maxSide: ViewerSession.maxTextureSide, cancelled: { false })
        XCTAssertEqual(r.rounds, UploadComparison.timedRounds)
        XCTAssertEqual(r.rows.count, 7)
        XCTAssertEqual(r.rows.first?.name, "current")
        for row in r.rows {
            print("UPLOAD-COMPARISON \(ext) \(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))")
            XCTAssertNil(row.error, "\(row.name): \(row.error ?? "")")
            XCTAssertNotNil(row.totalMs, "\(row.name) has no timing")
            XCTAssertLessThanOrEqual(row.maxDiff ?? 255, 1, "\(row.name) pixels differ from the current path")
        }
    }
}
