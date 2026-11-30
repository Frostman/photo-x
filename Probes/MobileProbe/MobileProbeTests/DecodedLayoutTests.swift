import XCTest
@testable import PhotoXProbe

/// Decodes one HIF/JPG per file type from the local `sample/` shoot and
/// checks the layout description the report uses (T8b). Prints the layouts
/// so a simulator run shows them; the device is the source of truth.
final class DecodedLayoutTests: XCTestCase {
    private static let sample = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // MobileProbeTests
        .deletingLastPathComponent()   // MobileProbe
        .deletingLastPathComponent()   // Probes
        .deletingLastPathComponent()   // repo root
        .appending(path: "sample")

    func testPreviewLayoutsAreDescribed() async throws {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Self.sample, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            throw XCTSkip("no sample/ in the repo")
        }
        var firstByType: [String: URL] = [:]
        for url in urls.sorted(by: { $0.path < $1.path }) {
            let ext = url.pathExtension.lowercased()
            if ["hif", "heif", "heic", "jpg", "jpeg"].contains(ext), firstByType[ext] == nil {
                firstByType[ext] = url
            }
        }
        guard !firstByType.isEmpty else { throw XCTSkip("no HIF/JPG in sample/") }
        let decoder = PreviewDecoder()
        for (ext, url) in firstByType.sorted(by: { $0.key < $1.key }) {
            let decoded = try await decoder.decode(url: url)
            let layout = ViewerSession.describeLayout(decoded.cgImage)
            print("decoded layout \(ext.uppercased()): \(layout)")
            XCTAssertTrue(layout.contains("-bit"), layout)
            XCTAssertFalse(layout.contains("alpha?") || layout.contains("order?"), "unrecognised field in \(layout)")
        }
    }
}
