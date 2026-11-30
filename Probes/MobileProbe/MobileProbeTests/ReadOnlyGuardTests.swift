import XCTest
@testable import PhotoXProbe

/// The probe must never write in the folder it opens (CLAUDE.md invariant 5).
///
/// 1. A source scan: every probe file and every shared PhotoX file the probe
///    compiles is checked for file-writing APIs. Each hit must be on the
///    allowlist below; all of those write inside the app's own container.
///    A new write anywhere fails this test until it's reviewed and listed.
/// 2. A behaviour check: every read path the probe has (the test runner, the
///    HIF/JPG and RAW decoders, grid thumbnails, XMP reading) runs over the
///    local `sample/` folder, and the folder must be byte-for-byte the same
///    listing afterwards: same names, sizes and modification dates, no new files.
final class ReadOnlyGuardTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // MobileProbeTests
        .deletingLastPathComponent()   // MobileProbe
        .deletingLastPathComponent()   // Probes
        .deletingLastPathComponent()   // repo root
    private static let probe = repo.appending(path: "Probes/MobileProbe")
    private static let sample = repo.appending(path: "sample")

    /// APIs that create, change or delete files.
    private static let writeAPI = try! NSRegularExpression(pattern: [
        #"write\(to"#, #"\.write\("#, "createFile", "createDirectory", "removeItem", "moveItem",
        "copyItem", "trashItem", "replaceItem", "setAttributes", "setResourceValue",
        #"FileHandle\((forWriting|forUpdating)"#, "O_WRONLY", "O_RDWR", "O_CREAT", "O_TRUNC",
        #"fopen\("#, #"unlink\("#, #"rename\("#, #"mkdir\("#, "ftruncate", "NSFileCoordinator",
        "UIDocument", "XMPSidecarWriter", "XMPWriteCoordinator", "CGImageDestination",
    ].joined(separator: "|"))

    /// (file name, text on the line). Every entry writes into the app's own
    /// container: Application Support/PhotoXProbe or Documents/Reports.
    private static let allowed: [(file: String, text: String)] = [
        ("FolderStore.swift", "FileManager.default.createDirectory(at: dir"),          // Application Support/PhotoXProbe
        ("FolderStore.swift", #"appendingPathExtension("unreadable.json")"#),          // backup of folders.json
        ("FolderStore.swift", "try? data?.write(to: url, options: .atomic)"),          // folders.json
        ("ViewerStats.swift", "createDirectory(at: Self.url.deletingLastPathComponent()"), // viewer-session.json's folder
        ("ViewerStats.swift", "enc.encode(copy).write(to: Self.url"),                  // viewer-session.json
        ("ProbeReport.swift", "FileManager.default.createDirectory(at: dir"),          // Documents/Reports
        ("ProbeReport.swift", "report.pasteText.write(to: url"),                       // Documents/Reports/probe-….txt
        ("ReadOnlyGuardTests.swift", ""),                                              // this file names the APIs
    ]

    func testSourcesWriteOnlyInsideTheAppContainer() throws {
        let files = try Self.auditedSources()
        XCTAssertGreaterThan(files.count, 40, "source list looks wrong: \(files.count) files")
        var unexpected: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let s = String(line)
                if s.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                guard Self.writeAPI.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil else { continue }
                let name = file.lastPathComponent
                if !Self.allowed.contains(where: { $0.file == name && ($0.text.isEmpty || s.contains($0.text)) }) {
                    unexpected.append("\(name):\(n + 1): \(s.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(unexpected, [], "file writes that aren't on the read-only allowlist")
    }

    func testEveryReadPathLeavesTheFolderUntouched() async throws {
        guard FileManager.default.fileExists(atPath: Self.sample.path) else { throw XCTSkip("no sample/ in the repo") }
        let before = try Self.snapshot(Self.sample)

        // Test runner (listing, header reads, full reads, metadata, XMP, thumbnails).
        let golden = Golden.load(from: Self.repo.appending(path: "build/probe/golden/golden.json"))
        if let golden {
            _ = BenchmarkRunner(folder: Self.sample, folderHash: "guard", golden: golden) { _ in }.run()
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.sample.path).sorted()
        let urls = names.map { Self.sample.appending(path: $0) }
        let previews = urls.filter { ["hif", "heif", "heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        // Grid thumbnails for every photo.
        for url in previews { _ = ThumbnailLoader.loadInstrumented(from: url, maxPixelSize: 240) }
        // Full decodes of one HIF/JPG and one RAW, as the viewer does them.
        if let first = previews.first { _ = try await PreviewDecoder().decode(url: first) }
        if let raw = urls.first(where: { $0.pathExtension.lowercased() == "arw" }) {
            _ = try? await RAWCoreImageDecoder().decode(url: raw)
        }
        // XMP reading for every pair.
        for url in previews {
            _ = XMPSidecarReader.read(for: PhotoEntry(rawURL: nil, previewURL: url,
                                                      stem: url.deletingPathExtension().lastPathComponent))
        }

        let after = try Self.snapshot(Self.sample)
        XCTAssertEqual(after.count, before.count, "files appeared or disappeared")
        for (name, b) in before {
            XCTAssertEqual(after[name], b, "\(name) changed")
        }
    }

    /// name → "size mtime" for every file, hidden ones included.
    private static func snapshot(_ dir: URL) throws -> [String: String] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
        var out: [String: String] = [:]
        for url in items {
            let v = try url.resourceValues(forKeys: Set(keys))
            out[url.lastPathComponent] = "\(v.fileSize ?? -1) \(v.contentModificationDate?.timeIntervalSince1970 ?? -1)"
        }
        return out
    }

    /// Every Swift file under Probes/MobileProbe plus the shared PhotoX files
    /// that project.yml compiles in.
    private static func auditedSources() throws -> [URL] {
        var files: [URL] = []
        if let e = FileManager.default.enumerator(at: probe, includingPropertiesForKeys: nil) {
            for case let url as URL in e where url.pathExtension == "swift" && !url.path.contains(".xcodeproj") {
                files.append(url)
            }
        }
        let yml = try String(contentsOf: probe.appending(path: "project.yml"), encoding: .utf8)
        for line in yml.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- path: ../../"), t.hasSuffix(".swift") else { continue }
            files.append(repo.appending(path: String(t.dropFirst("- path: ../../".count))))
        }
        return files
    }
}
