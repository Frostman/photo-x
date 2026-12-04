import Darwin
import XCTest
@testable import PhotoXProbe

/// The probe writes in the folder it opens only `<stem>.xmp` sidecars (and
/// their own temp file), only through `XMPFileWrite`, and only when the
/// folder's Write XMP switch is on (CLAUDE.md invariant 5).
///
/// 1. A source scan: every probe app file and every shared PhotoX file the
///    probe compiles is checked for file-writing APIs. Each hit must be one
///    of the allowlisted lines below, matched in full and exactly once: all
///    of them write inside the app's own container, except `XMPFileWrite`'s.
///    A new write anywhere fails this test until it's reviewed and listed.
///    Test targets aren't scanned (they don't ship; they write only into
///    temporary folders).
/// 2. A behaviour check: the probe's read paths (the test runner, the HIF/JPG
///    and both RAW decoders, the direct-to-GPU RAW render, grid thumbnails,
///    XMP reading) run over the local `sample/` folder. Afterwards every file
///    and folder in it must have the same name, size, modification date,
///    permissions and extended attributes, and nothing may appear or vanish.
final class ReadOnlyGuardTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // MobileProbeTests
        .deletingLastPathComponent()   // MobileProbe
        .deletingLastPathComponent()   // Probes
        .deletingLastPathComponent()   // repo root
    private static let probe = repo.appending(path: "Probes/MobileProbe")
    private static let sample = repo.appending(path: "sample")

    /// APIs that create, change or delete files or their attributes.
    private static let writeAPI = try! NSRegularExpression(pattern: [
        // Foundation
        #"write\(to"#, #"\.write\("#, #"write[A-Za-z]*Representation"#, "writePropertyList", "writeJSONObject",
        "createFile", "createDirectory", "removeItem", "moveItem", "copyItem", "linkItem", "trashItem",
        "replaceItem", "createSymbolicLink", "setAttributes", "setResourceValue", "itemReplacementDirectory",
        #"FileHandle\((forWriting|forUpdating)"#, "OutputStream", "NSFileCoordinator", "UIDocument",
        // POSIX / Darwin
        "O_WRONLY", "O_RDWR", "O_CREAT", "O_TRUNC", "O_APPEND", #"\bopen\("#, #"\bopenat\("#, #"\bcreat\("#,
        #"\bfopen\("#, #"\bp?write\("#, #"\bunlink(at)?\("#, #"\brename(at)?\("#, #"\bmkdir(at)?\("#,
        #"\bf?truncate\("#, #"\bf?setxattr\("#, #"\bremovexattr\("#, #"\butimes\("#, #"\bf?chmod\("#,
        #"\bf?chown\("#, #"\bcopyfile\("#, #"\bclonefile\("#, #"\bsymlink\("#, #"\blink\("#,
        #"\brmdir\("#, #"\bf?write[v]?\("#, #"\bpwritev?\("#, #"\bremovefile\("#, #"\bf?chflags\("#,
        #"\bf?utimes\("#, #"\butimensat\("#, #"\b(link|symlink)at\("#, #"FileWrapper"#, #"NSFileVersion"#, #"(?<!func )(?<![.\w])remove\("#, #"Darwin\.remove\("#, #"\brenamex?_np\("#, #"\brenameatx_np\("#, #"\bmkstemp"#, #"\bexchangedata\("#,
        // Image I/O, Core Graphics, PhotoX writers
        "CGImageDestination", "CGDataConsumer", "XMPSidecarWriter", "XMPWriteCoordinator",
    ].joined(separator: "|"))

    /// Allowed write lines: (file name, the whole trimmed line, the line
    /// before it must contain this, or "" for no check). Each must occur
    /// exactly once. All of them write into the app's own container, except
    /// the XMP ones marked "NEXT TO THE PHOTOS".
    private static let allowed: [(file: String, line: String, previous: String)] = [
        // Application Support/PhotoXProbe/folders.json (+ a backup if it can't be read)
        ("FolderStore.swift", "try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)",
         "URL.applicationSupportDirectory"),
        ("FolderStore.swift", #"try? data.write(to: storeURL.deletingPathExtension().appendingPathExtension("unreadable.json"))"#, ""),
        ("FolderStore.swift", "try? data?.write(to: storeURL, options: .atomic)", ""),
        // Application Support/PhotoXProbe/viewer-session.json
        ("ViewerStats.swift", "try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)", ""),
        ("ViewerStats.swift", "try? enc.encode(copy).write(to: Self.url, options: .atomic)", ""),
        // Application Support/PhotoXProbe/m3.json and m3-in-flight.txt (crash marker)
        ("M3Log.swift", "try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)", ""),
        ("M3Log.swift", "try? enc.encode(state).write(to: url, options: .atomic)", ""),
        ("M3Log.swift", "try? Data(text.utf8).write(to: markerURL, options: .atomic)", ""),
        ("M3Log.swift", "try? FileManager.default.removeItem(at: markerURL)", ""),
        // Documents/Reports/probe-….txt
        ("ProbeReport.swift", "try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)",
         "URL.documentsDirectory"),
        ("ProbeReport.swift", "try report.pasteText.write(to: url, atomically: true, encoding: .utf8)", ""),
        // Application Support/PhotoXProbe/xmp-test.json and xmp-test-backup/ (original XMPs)
        ("XMPTest.swift", "try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)", ""),
        ("XMPTest.swift", "try? enc.encode(stored).write(to: storeURL, options: .atomic)", ""),
        ("XMPTest.swift", "try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)",
         "do {"),
        ("XMPTest.swift", "for (name, data) in originals { try data.write(to: dir.appending(path: name)) }", ""),
        // NEXT TO THE PHOTOS: `<stem>.xmp` and its temp file, nothing else.
        // `write(_:to:method:drive:replacing:)` refuses any target that isn't a
        // `<stem>.xmp`, and any folder no longer on the expected drive.
        ("XMPFileWrite.swift", "static func write(_ data: Data, to xmp: URL, method: Method, drive: Drive, replacing: Bool) -> Result {", ""),
        ("XMPFileWrite.swift", "let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)", ""),
        ("XMPFileWrite.swift", "} else if renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 {", ""),
        ("XMPFileWrite.swift", "renameat(dir, temp, dir, name) == 0 ? 0 : errno", ""),
        ("XMPFileWrite.swift", "try data.write(to: xmp, options: .atomic)", ""),
        ("XMPFileWrite.swift", "let flags = replacing ? O_WRONLY | O_TRUNC | O_NOFOLLOW : O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW", ""),
        ("XMPFileWrite.swift", "let fd = openat(dir, name, flags, 0o644)", ""),
        ("XMPFileWrite.swift", "let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)", ""),
        ("XMPFileWrite.swift", "_ = unlinkat(dir, temp, 0)", ""),
        // Every caller of XMPFileWrite: the viewer's queue and the XMP test
        // (see testWritersAreOnlyReachedBehindTheDriveCheck).
        ("XMPWriteQueue.swift", "let result = XMPFileWrite.write(updated, to: url, method: method, drive: drive, replacing: original != nil)", ""),
        ("XMPTest.swift", "let r = XMPFileWrite.write(original, to: url, method: .tempRename, drive: drive, replacing: current != nil)", ""),
        ("XMPTest.swift", "let r = XMPFileWrite.write(updated, to: url, method: method, drive: drive, replacing: current != nil)", ""),
        ("XMPTest.swift", "let r = XMPFileWrite.write(empty, to: url, method: .tempRename, drive: drive, replacing: true)", ""),
        // A coordinated READ of the picked folder (FolderDiagnostics): no write.
        ("FolderDiagnostics.swift", "let coordinator = NSFileCoordinator(filePresenter: nil)", ""),
        // Application Support/PhotoXProbe/xmp-unsaved.json, xmp-test-in-flight.json, old backups
        ("XMPWriteQueue.swift", "try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)", ""),
        ("XMPWriteQueue.swift", "try? enc.encode(list).write(to: url, options: .atomic)", ""),
        ("XMPWriteQueue.swift", #"try? data.write(to: url.deletingPathExtension().appendingPathExtension("unreadable.json"))"#, ""),
        ("XMPTest.swift", "return (try? data.write(to: markerURL, options: .atomic)) != nil", ""),
        ("XMPTest.swift", "try? FileManager.default.removeItem(at: markerURL)", ""),
        ("XMPTest.swift", "try? FileManager.default.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))", ""),
    ]
    /// Where those files live; checked so an allowed line can't be pointed elsewhere.
    private static let containerChecks: [(file: String, text: String)] = [
        ("FolderStore.swift", #"URL.applicationSupportDirectory.appending(path: "PhotoXProbe""#),
        ("ViewerStats.swift", #"URL.applicationSupportDirectory.appending(path: "PhotoXProbe/viewer-session.json")"#),
        ("ProbeReport.swift", #"URL.documentsDirectory.appending(path: "Reports""#),
        ("M3Log.swift", #"URL.applicationSupportDirectory.appending(path: "PhotoXProbe", directoryHint: .isDirectory)"#),
        ("M3Log.swift", #"markerURL = directory.appending(path: "m3-in-flight.txt")"#),
        ("M3Log.swift", #"private var url: URL { directory.appending(path: "m3.json") }"#),
        ("XMPTest.swift", #"static let storeURL = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test.json")"#),
        ("XMPTest.swift", #"static let backupRoot = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test-backup", directoryHint: .isDirectory)"#),
        ("XMPTest.swift", "cancel: CancelFlag, backupDir: URL = backupRoot, progress: (String) -> Void)"),
        ("XMPTest.swift", #"static let markerURL = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test-in-flight.json")"#),
        ("XMPWriteQueue.swift", #"static let url = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-unsaved.json")"#),
        ("XMPFileWrite.swift", #"guard xmp.pathExtension.lowercased() == "xmp", !xmp.lastPathComponent.hasPrefix(".") else {"#),
    ]

    func testSourcesWriteOnlyInsideTheAppContainer() throws {
        let files = try Self.auditedSources()
        XCTAssertGreaterThan(files.count, 40, "source list looks wrong: \(files.count) files")
        var unexpected: [String] = []
        var seen = Array(repeating: 0, count: Self.allowed.count)
        for file in files where !file.path.contains("/MobileProbeTests/") && !file.path.contains("/MobileProbeUITests/") {
            let name = file.lastPathComponent
            let lines = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            for (n, line) in lines.enumerated() {
                if line.hasPrefix("//") || line.hasPrefix("///") { continue }
                // `open[at]([dir, ]path, O_RDONLY[ | O_DIRECTORY | O_NOFOLLOW])` is a read: drop that call
                // before checking the rest of the line.
                let checked = line.replacingOccurrences(of: #"open(at)?\(([^,()]+, )?[^,()]+, O_RDONLY( \| O_(DIRECTORY|NOFOLLOW))*\)"#,
                                                        with: "READ", options: .regularExpression)
                guard Self.writeAPI.firstMatch(in: checked, range: NSRange(checked.startIndex..., in: checked)) != nil else { continue }
                let previous = n > 0 ? lines[n - 1] : ""
                if let i = Self.allowed.firstIndex(where: {
                    $0.file == name && $0.line == line && ($0.previous.isEmpty || previous.contains($0.previous))
                }) {
                    seen[i] += 1
                } else {
                    unexpected.append("\(name):\(n + 1): \(line)")
                }
            }
        }
        XCTAssertEqual(unexpected, [], "file writes that aren't on the read-only allowlist")
        for (i, entry) in Self.allowed.enumerated() {
            XCTAssertEqual(seen[i], 1, "allowlisted line should appear exactly once: \(entry.file): \(entry.line)")
        }
        for check in Self.containerChecks {
            let file = try XCTUnwrap(files.first { $0.lastPathComponent == check.file }, check.file)
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(check.text),
                          "\(check.file) no longer keeps its file in the app container")
        }
    }

    /// Everything that can write next to the photos is reached only from
    /// the expected files, and in ProbeModel only after the drive check
    /// (`writesAllowed`) in the same function.
    func testWritersAreOnlyReachedBehindTheDriveCheck() throws {
        let rules: [(call: String, files: Set<String>)] = [
            ("XMPFileWrite.write(", ["XMPWriteQueue.swift", "XMPTest.swift"]),
            ("XMPWriteQueue.apply(", ["XMPBench.swift"]),
            ("XMPWriteQueue(", ["ProbeModel.swift"]),
            ("XMPTest.run(", ["ProbeModel.swift"]),
            ("XMPTest.restore(", ["ProbeModel.swift"]),
            ("XMPBench.run(", ["XMPTest.swift"]),
        ]
        for file in try Self.auditedSources()
        where !file.path.contains("/MobileProbeTests/") && !file.path.contains("/MobileProbeUITests/") {
            let name = file.lastPathComponent
            let text = try String(contentsOf: file, encoding: .utf8)
            for rule in rules where text.contains(rule.call) {
                XCTAssertTrue(rule.files.contains(name), "\(name) calls \(rule.call)")
            }
            guard name == "ProbeModel.swift" else { continue }
            for call in ["XMPWriteQueue(", "XMPTest.run(", "XMPTest.restore("] {
                var rest = text[...]
                var found = 0
                while let r = rest.range(of: call) {
                    found += 1
                    let before = text[..<r.lowerBound]
                    let fn = before.range(of: "func ", options: .backwards).map { before[$0.lowerBound...] } ?? before
                    XCTAssertTrue(fn.contains("Self.writesAllowed("), "\(call) in ProbeModel without the drive check")
                    rest = text[r.upperBound...]
                }
                XCTAssertGreaterThan(found, 0, "\(call) not found in ProbeModel")
            }
        }
    }

    /// `XMPTest.run(backupDir:)` exists for tests; app code must use the
    /// default (the app container) for the copies of original XMPs.
    func testXMPTestBackupsStayInTheAppContainer() throws {
        for file in try Self.auditedSources()
        where !file.path.contains("/MobileProbeTests/") && file.lastPathComponent != "XMPTest.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("backupDir:"), "\(file.lastPathComponent) passes its own backup folder")
        }
    }

    /// `M3Log(directory:)` exists for tests; app code must use the default
    /// (the app container), or its allowlisted writes could land elsewhere.
    func testM3LogIsOnlyMadeWithTheDefaultFolderInAppCode() throws {
        for file in try Self.auditedSources() where !file.path.contains("/MobileProbeTests/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("M3Log.init("), "\(file.lastPathComponent) calls M3Log.init directly")
            var rest = text[...]
            while let r = rest.range(of: "M3Log(") {
                XCTAssertTrue(text[r.upperBound...].hasPrefix(")"),
                              "\(file.lastPathComponent) makes an M3Log with a folder argument")
                rest = text[r.upperBound...]
            }
        }
    }

    func testEveryReadPathLeavesTheFolderUntouched() async throws {
        guard FileManager.default.fileExists(atPath: Self.sample.path) else { throw XCTSkip("no sample/ in the repo") }
        let before = try Self.snapshot(Self.sample)
        XCTAssertFalse(before.isEmpty)

        // Test runner (listing, header reads, full reads, metadata, XMP, thumbnails).
        let golden = try XCTUnwrap(Golden.load(from: Self.repo.appending(path: "build/probe/golden/golden.json")),
                                   "no golden.json; run: just probe-golden")
        _ = BenchmarkRunner(folder: Self.sample, folderHash: "guard", golden: golden) { _ in }.run()

        let names = try FileManager.default.contentsOfDirectory(atPath: Self.sample.path).sorted()
        let urls = names.map { Self.sample.appending(path: $0) }
        let previews = urls.filter { ["hif", "heif", "heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        let raw = try XCTUnwrap(urls.first { $0.pathExtension.lowercased() == "arw" }, "no ARW in sample/")
        let first = try XCTUnwrap(previews.first, "no HIF/JPG in sample/")

        // Full decodes as the viewer does them, plus the comparison test's paths.
        _ = try await PreviewDecoder().decode(url: first)
        _ = try await RAWCoreImageDecoder().decode(url: raw)
        _ = try await RAWImageIODecoder().decode(url: raw)
        // The simulator's GPU may refuse the full-size texture; the file is read either way.
        _ = try? await RAWCoreImageDecoder.renderToTexture(url: raw, maxSide: ViewerSession.maxTextureSide)

        // Grid thumbnails through the grid's own queue, for every photo.
        let cancel = CancelFlag()
        let grid = await GridThumbnails(cancel: cancel, track: { body in Task { await body() } }, onLoaded: { _ in })
        for url in previews {
            let entry = PhotoEntry(rawURL: nil, previewURL: url, stem: url.deletingPathExtension().lastPathComponent)
            _ = await grid.image(for: entry)
        }

        // M3: listing, cache-skipping reads (head, offset, whole), the pull loop.
        let m3Files = M3Runner.images(in: Self.sample)
        if let h = try? M3Runner.openUncached(first) {
            _ = M3Runner.readHead(h)
            _ = M3Runner.readHead(h, at: 1 << 20)
            try? h.close()
        }
        _ = try M3Runner.readWhole(first, cancel: CancelFlag())
        let stop = CancelFlag()
        Task { try? await Task.sleep(for: .seconds(2)); stop.set() }
        _ = await M3Runner.pull(Array(m3Files.prefix(10)), cancel: stop, live: M3Runner.Live(),
                                log: M3Log(directory: FileManager.default.temporaryDirectory.appending(path: "m3-guard")))

        // Folder diagnostics: every listing method, a coordinated read, a named lookup.
        _ = FolderDiagnostics.run(folder: Self.sample, folderHash: "guard", name: first.lastPathComponent, cancel: CancelFlag())

        // XMP reading for every pair.
        for url in previews {
            _ = XMPSidecarReader.read(for: PhotoEntry(rawURL: nil, previewURL: url,
                                                      stem: url.deletingPathExtension().lastPathComponent))
        }

        let after = try Self.snapshot(Self.sample)
        XCTAssertEqual(Set(after.keys), Set(before.keys), "files appeared or disappeared")
        for (path, b) in before {
            XCTAssertEqual(after[path], b, "\(path) changed")
        }
    }

    /// Relative path → size, modification date, permissions and extended
    /// attribute names, for the folder itself and everything under it
    /// (hidden files included). A file created and deleted again still
    /// changes the folder's own modification date.
    private static func snapshot(_ root: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        func record(_ url: URL, _ rel: String) throws {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (a[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            let perms = (a[.posixPermissions] as? NSNumber)?.intValue ?? -1
            out[rel] = "\(size) \(mtime) \(String(perms, radix: 8)) [\(xattrNames(url).joined(separator: ","))]"
        }
        try record(root, ".")
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = e?.nextObject() as? URL {
            try record(url, String(url.path.dropFirst(root.path.count + 1)))
        }
        return out
    }

    private static func xattrNames(_ url: URL) -> [String] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        guard listxattr(url.path, &buffer, size, XATTR_NOFOLLOW) == size else { return ["?"] }
        return buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }.sorted()
    }

    /// Every Swift file under Probes/MobileProbe plus the shared PhotoX files
    /// (or folders) that project.yml compiles in.
    private static func auditedSources() throws -> [URL] {
        var files: [URL] = []
        func addSwift(under dir: URL) {
            guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return }
            for case let url as URL in e where url.pathExtension == "swift" && !url.path.contains(".xcodeproj") {
                files.append(url)
            }
        }
        addSwift(under: probe)
        let yml = try String(contentsOf: probe.appending(path: "project.yml"), encoding: .utf8)
        for line in yml.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- path: ../../") else { continue }
            let url = repo.appending(path: String(t.dropFirst("- path: ../../".count)))
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue { addSwift(under: url) } else if url.pathExtension == "swift" { files.append(url) }
        }
        return files
    }
}
