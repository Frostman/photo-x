import XCTest
@testable import PhotoXProbe

/// Runs HIF step 2's comparison on one HIF from `sample/`: every path must
/// decode and upload, and the 10-bit-as-is path must give the same pixels
/// as today's 8-bit path (within rounding). Timings are only printed; the
/// device run is the source of truth for them.
final class HIFUploadComparisonTests: XCTestCase {
    private static let sample = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "sample")

    func testEveryPathRunsAndTenBitMatchesCurrent() throws {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: Self.sample.path),
              let hif = names.sorted().first(where: { $0.lowercased().hasSuffix(".hif") }) else {
            throw XCTSkip("no HIF in sample/")
        }
        let r = HIFUploadComparison.run(url: Self.sample.appending(path: hif),
                                        maxSide: ViewerSession.maxTextureSide, cancelled: { false })
        let rows: [(String, HIFUploadComparison.Row?)] = [("current", r.current), ("native10bit", r.native10bit),
                                                          ("noFloat", r.noFloat), ("sdr", r.sdr),
                                                          ("thumbnailAPI", r.thumbnailAPI)]
        for (name, row) in rows {
            print("HIF-UPLOAD \(name): \(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))")
        }
        XCTAssertNil(r.current?.error)
        XCTAssertNotNil(r.current?.uploadMs)
        XCTAssertEqual(r.current?.maxDiff, 0)
        XCTAssertNil(r.native10bit?.error, "10-bit path: \(r.native10bit?.error ?? "")")
        XCTAssertNotNil(r.native10bit?.uploadMs)
        XCTAssertLessThanOrEqual(r.native10bit?.maxDiff ?? 255, 1, "10-bit pixels differ from the 8-bit path")
        for (name, row) in rows.dropFirst(2) {
            XCTAssertNotNil(row?.decodeMs, "\(name) didn't decode: \(row?.error ?? "")")
        }
    }
}
