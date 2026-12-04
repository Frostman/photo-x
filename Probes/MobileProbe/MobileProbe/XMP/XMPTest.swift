import CryptoKit
import Darwin
import Foundation

/// "XMP test": real sidecar writes on a folder whose "Write XMP" switch is
/// on (a spare card or a copy). Up to 6 photos (some with an XMP already,
/// some without) go through every way of building and writing the file:
///
/// - each `XMPFileWrite.Method` with the smallest text edit, and the
///   recommended method with the ImageIO rewrite, 6 ratings in a row;
/// - a burst of 20 quick writes on one photo, and one write to every
///   photo at the same time;
/// - a benchmark (`XMPBench`, ~30 s): ratings per second one at a time and
///   in parallel, and a fast-culling pace, to see whether writes need
///   throttling;
///
/// After every write the file is read back past the file cache and must
/// hold exactly the bytes written, the intended rating, and every other
/// value of the photo's original XMP. At the end each XMP gets its
/// original bytes back (a sidecar the test created keeps no rating).
///
/// The folder is listed (hidden files, sizes, dates, extended attributes)
/// before and after: anything that appeared besides the tested
/// `<stem>.xmp` files, and any change to a photo or another XMP, is
/// reported. Originals' bytes are copied to the app's own storage first,
/// and the expected final bytes are kept there so "Check again" can
/// compare after a replug or relaunch.
enum XMPTest {
    static let ratings: [Int?] = [5, 2, -1, nil, 3, 1]
    static let maxPhotos = 6

    enum Edit: String, Codable, Sendable { case text, imageIO }

    struct Row: Codable, Sendable {
        var method: XMPFileWrite.Method
        var edit: Edit
        var writes = 0
        /// Written and read back exactly as intended.
        var verified = 0
        var failed = 0
        /// Not written: the check before writing found a problem.
        var refused = 0
        var ms: Stats = Stats([])
        /// Step text → how often ("fullfsync ok", "rename errno 22").
        var steps: [String: Int] = [:]
        /// Error or refusal text → how often (no names).
        var errors: [String: Int] = [:]
    }

    struct Recheck: Codable, Sendable {
        var at: Date
        var total: Int
        var matched: Int
        var differing: Int
        var missing: Int
        /// Couldn't be read (card gone, another drive, I/O error): not the same as missing.
        var unreadable: Int?
        /// Names that appeared or vanished since the test ended, by kind.
        var changedSince: [String: Int]
    }

    struct Result: Codable, Sendable {
        var at: Date
        var folderHash: String
        var fsType: String?
        var photos = 0
        var photosWithXMP = 0
        /// The folder listed empty (a Samba share through Files), so photos
        /// were found by the sample's known file names, and the folder check
        /// covers only those names and the test's own temp names.
        var byKnownNames = false
        var rows: [Row] = []
        var burst = "not run"
        var parallel = "not run"
        var bench: XMPBench.Result?
        var restore = "not run"
        /// Sidecars the test created; they stay, with no rating.
        var createdSidecars = 0
        /// Anything that appeared or vanished besides the tested XMPs, by kind.
        var unexpected: [String: Int] = [:]
        /// Photos (or other files) whose size or date changed: must be 0.
        var originalsChanged = 0
        /// XMPs the test didn't touch that changed: must be 0.
        var otherXMPChanged = 0
        /// Extended attributes that appeared on the tested XMPs (on exFAT
        /// macOS keeps them in `._` files).
        var xattrsAdded: [String: Int] = [:]
        var stopped = false
        var outcome = ""
        var recheck: Recheck?
    }

    /// Kept in the app's own storage: the result, and what the tested files
    /// should hold now (name → SHA-256), for "Check again".
    struct Stored: Codable, Sendable {
        var result: Result
        var folderID: UUID
        var expected: [String: String]
        var after: [String: String]
    }

    static let storeURL = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test.json")
    static let backupRoot = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test-backup", directoryHint: .isDirectory)

    static func load() -> Stored? {
        guard let data = try? Data(contentsOf: storeURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Stored.self, from: data)
    }

    static func save(_ stored: Stored) {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(stored).write(to: storeURL, options: .atomic)
    }

    // MARK: - Interrupted-test marker

    /// Written before the test's first write, removed once every XMP has
    /// its original bytes back. Still there at launch = the test was cut
    /// short (app killed, card pulled) and test ratings may be on the card:
    /// "Restore originals" puts the backups back.
    struct Marker: Codable, Sendable {
        var folderID: UUID
        var folderHash: String
        /// Volume UUID hash: with `folderHash`, finds the folder again after it's re-picked.
        var volume: String?
        var at: Date
        /// Backup folder name under `backupRoot`.
        var backup: String
        /// XMP file names with an original (backed up), and those the test creates.
        var withOriginal: [String]
        var created: [String]
    }

    static let markerURL = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-test-in-flight.json")

    static func loadMarker() -> Marker? {
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Marker.self, from: data)
    }

    static func saveMarker(_ marker: Marker) -> Bool {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(marker) else { return false }
        return (try? data.write(to: markerURL, options: .atomic)) != nil
    }

    static func clearMarker() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    // MARK: - Run

    static func run(folder: URL, folderID: UUID, folderHash: String, volume: String? = nil, known: [String] = [],
                    byNameOnly: Bool = false,
                    fsType: String?, drive: XMPFileWrite.Drive,
                    cancel: CancelFlag, backupDir: URL = backupRoot, progress: (String) -> Void)
        -> (result: Result, expected: [String: String], after: [String: String]) {
        var result = Result(at: .now, folderHash: folderHash, fsType: fsType)
        // `byNameOnly`: tests use it to take the path an empty-listing share takes.
        var photos = byNameOnly ? [] : pick(in: folder)
        if photos.isEmpty, !known.isEmpty {
            photos = pick(names: known.filter { exists(folder.appending(path: $0, directoryHint: .notDirectory)) }, in: folder)
            result.byKnownNames = !photos.isEmpty
        }
        // Names checked one by one as well as listed: on a share that lists
        // empty, these are what the before/after check can see.
        let probe = known + photos.flatMap { p -> [String] in
            let x = p.xmpURL.lastPathComponent
            return [x, XMPFileWrite.tempName(for: p.xmpURL), "._" + x, "._" + XMPFileWrite.tempName(for: p.xmpURL)]
        } + [".TemporaryItems"]
        guard !photos.isEmpty else {
            result.outcome = "no HIF/JPG photos in this folder"
            return (result, [:], [:])
        }
        result.photos = photos.count
        let before = snapshot(folder, probe: probe)
        var originals: [String: Data] = [:]
        for p in photos {
            do {
                if let data = try XMPFileWrite.read(p.xmpURL, drive: drive) {
                    originals[p.xmpURL.lastPathComponent] = data
                } else if exists(p.xmpURL) {
                    // Seen by name but read as missing: never treat it as one the test creates.
                    result.outcome = "an XMP is there but reads as missing; nothing written"
                    return (result, [:], before)
                }
            } catch {
                result.outcome = "couldn't read an existing XMP; nothing written"
                return (result, [:], before)
            }
        }
        result.photosWithXMP = originals.count

        // Backups and the in-flight marker first: nothing is written on the
        // drive unless both are safely in the app's storage.
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let dir = backupDir.appending(path: stamp, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, data) in originals { try data.write(to: dir.appending(path: name)) }
        } catch {
            result.outcome = "couldn't back up the original XMPs; nothing written"
            return (result, [:], before)
        }
        pruneBackups(in: backupDir, keep: 10)
        let names = photos.map(\.xmpURL.lastPathComponent)
        let marker = Marker(folderID: folderID, folderHash: folderHash, volume: volume, at: .now, backup: stamp,
                            withOriginal: names.filter { originals[$0] != nil },
                            created: names.filter { originals[$0] == nil })
        guard backupDir != backupRoot || saveMarker(marker) else {
            result.outcome = "couldn't save the test marker; nothing written"
            return (result, [:], before)
        }

        var problems: [String] = []
        let plan: [(XMPFileWrite.Method, Edit)] = XMPFileWrite.Method.allCases.map { ($0, .text) } + [(.tempRename, .imageIO)]
        for (i, (method, edit)) in plan.enumerated() where !cancel.isSet {
            progress("XMP test: \(method.rawValue) + \(edit.rawValue) edit (\(i + 1) of \(plan.count))…")
            var row = Row(method: method, edit: edit)
            var ms: [Double] = []
            for p in photos where !cancel.isSet {
                let original = originals[p.xmpURL.lastPathComponent]
                for rating in ratings where !cancel.isSet {
                    switch writeOnce(p.xmpURL, rating: rating, method: method, edit: edit, drive: drive,
                                     original: original, row: &row) {
                    case .refused: break
                    case .done(let t): ms.append(t); continue
                    case .unchanged: continue
                    }
                    break
                }
            }
            row.ms = Stats(ms)
            if row.failed > 0 { problems.append("\(row.failed) \(method.rawValue) writes failed") }
            // A refused ImageIO rewrite is a finding (it would change values),
            // a refused text edit is a problem.
            if edit == .text, row.refused > 0 { problems.append("\(row.refused) text edits refused") }
            result.rows.append(row)
        }

        if !cancel.isSet {
            progress("XMP test: burst of 20 writes on one photo…")
            var row = Row(method: .tempRename, edit: .text)
            var last: Int?
            var ms: [Double] = []
            let url = photos[0].xmpURL
            for n in 0 ..< 20 where !cancel.isSet {
                let rating = n % 5 + 1
                if case .done(let t) = writeOnce(url, rating: rating, method: .tempRename, edit: .text, drive: drive,
                                                 original: originals[url.lastPathComponent], row: &row) { ms.append(t) }
                last = rating
            }
            let final = (try? XMPFileWrite.readBack(url, drive: drive)).flatMap(XMPEdit.readRating)
            result.burst = "\(row.verified)/\(row.writes) verified, p50 \(Stats(ms).p50) ms, final rating \(final == last ? "ok" : "WRONG")"
            if row.verified != row.writes || final != last { problems.append("burst failed") }
        }

        if !cancel.isSet, photos.count > 1 {
            progress("XMP test: one write to every photo at the same time…")
            let rows = UnsafeRows(count: photos.count)
            DispatchQueue.concurrentPerform(iterations: photos.count) { i in
                var row = Row(method: .tempRename, edit: .text)
                let url = photos[i].xmpURL
                _ = writeOnce(url, rating: 4, method: .tempRename, edit: .text, drive: drive,
                              original: originals[url.lastPathComponent], row: &row)
                rows.set(i, row)
            }
            let all = rows.values
            let verified = all.map(\.verified).reduce(0, +), writes = all.map(\.writes).reduce(0, +)
            result.parallel = "\(verified)/\(writes) verified"
            let errors = all.flatMap(\.errors.keys)
            if !errors.isEmpty { result.parallel += " · " + Set(errors).sorted().joined(separator: "; ") }
            if verified != writes || !errors.isEmpty { problems.append("writes at once failed") }
        }

        if !cancel.isSet {
            let bench = XMPBench.run(photos, drive: drive, cancel: cancel, progress: progress)
            result.bench = bench
            let failed = bench.levels.map(\.failed).reduce(0, +) + (bench.pace?.failed ?? 0)
            if failed > 0 { problems.append("\(failed) benchmark writes failed") }
        }

        // Always put the originals back, even after Stop: a few small writes.
        progress("XMP test: restoring the original XMPs…")
        let back = restore(folder: folder, drive: drive, originals: originals, created: marker.created)
        result.createdSidecars = back.created
        result.restore = "\(back.restored)/\(photos.count) restored" + (back.errors.isEmpty ? "" : " · " + back.errors.joined(separator: "; "))
        if back.restored == photos.count {
            if backupDir == backupRoot { clearMarker() }
        } else {
            problems.insert("RESTORE FAILED: \(photos.count - back.restored) XMPs differ from their originals (use Restore originals)", at: 0)
        }

        let after = snapshot(folder, probe: probe)
        let tested = Set(names)
        for name in Set(before.keys).symmetricDifference(after.keys) where !tested.contains(name) {
            result.unexpected[category(name), default: 0] += 1
        }
        for (name, b) in before where !tested.contains(name) && name != "." {
            guard let a = after[name], a != b else { continue }
            if name.lowercased().hasSuffix(".xmp") { result.otherXMPChanged += 1 } else { result.originalsChanged += 1 }
        }
        for name in names {
            let was = Set(xattrs(field: before[name]))
            for x in xattrs(field: after[name]) where !was.contains(x) {
                result.xattrsAdded[x, default: 0] += 1
            }
        }

        var expected: [String: String] = [:]
        for name in names {
            if let data = try? XMPFileWrite.readBack(folder.appending(path: name), drive: drive) { expected[name] = sha256(data) }
        }
        result.stopped = cancel.isSet
        let clean = result.unexpected.isEmpty && result.originalsChanged == 0 && result.otherXMPChanged == 0
        if !clean { problems.append("OTHER CHANGES IN THE FOLDER") }
        result.outcome = (result.stopped ? "stopped · " : "")
            + (problems.isEmpty ? "all writes verified · nothing else changed" : problems.joined(separator: " · "))
        return (result, expected, after)
    }

    /// Puts each XMP back: originals byte for byte; a sidecar the test
    /// created keeps no rating (it isn't deleted). Used at the end of the
    /// test and by "Restore originals" after an interrupted one.
    ///
    /// Only a file that still looks like the test's own is replaced: the
    /// backup with a different rating and date (or a write cut short that
    /// doesn't parse). Anything else, e.g. a same-named folder on another
    /// share, is left alone and reported.
    static func restore(folder: URL, drive: XMPFileWrite.Drive, originals: [String: Data],
                        created: [String]) -> (restored: Int, created: Int, errors: [String]) {
        var restored = 0, createdCount = 0
        var errors: Set<String> = []
        for (name, original) in originals {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let current: Data?
            do { current = try XMPFileWrite.read(url, drive: drive) } catch { errors.insert("couldn't read an XMP"); continue }
            if current == original { restored += 1; continue }
            if let current, !isTestState(current, original: original) {
                errors.insert("an XMP doesn't look like the test's (other values differ): left as it is")
                continue
            }
            let r = XMPFileWrite.write(original, to: url, method: .tempRename, drive: drive, replacing: current != nil)
            if r.ok, (try? XMPFileWrite.readBack(url, drive: drive)) == original { restored += 1 } else {
                errors.insert(r.error ?? "read back differs")
            }
        }
        for name in created {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let current: Data?
            do { current = try XMPFileWrite.read(url, drive: drive) } catch { errors.insert("couldn't read an XMP"); continue }
            guard let current else { restored += 1; continue }
            createdCount += 1
            if XMPEdit.readRating(current) == nil, XMPEdit.parses(current) { restored += 1; continue }
            guard isTestState(current, original: nil) else {
                errors.insert("an XMP doesn't look like the test's (other values differ): left as it is")
                continue
            }
            // A rating, or cut short mid-write (empty or partial, doesn't
            // parse): the test's own file gets the empty template.
            let empty = Data(XMPEdit.emptyTemplate(date: XMPEdit.stamp(.now)).utf8)
            let r = XMPFileWrite.write(empty, to: url, method: .tempRename, drive: drive, replacing: true)
            if r.ok, (try? XMPFileWrite.readBack(url, drive: drive)) == empty { restored += 1 } else {
                errors.insert(r.error ?? "read back differs")
            }
        }
        return (restored, createdCount, errors.sorted())
    }

    /// `current` differs from `original` (nil: a file the test created) only
    /// in rating and date, or is a write cut short that doesn't parse.
    private static func isTestState(_ current: Data, original: Data?) -> Bool {
        guard XMPEdit.parses(current) else { return true }
        return XMPEdit.problem(original: original, updated: current, rating: XMPEdit.readRating(current)) == nil
    }

    /// Keeps the newest `keep` backup folders (names are timestamps).
    private static func pruneBackups(in root: URL, keep: Int) {
        let dirs = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        for name in dirs.dropLast(keep) {
            try? FileManager.default.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
        }
    }

    private enum WriteOutcome { case done(Double), unchanged, refused }

    /// One edit + write + read-back of one XMP, counted in `row`.
    private static func writeOnce(_ url: URL, rating: Int?, method: XMPFileWrite.Method, edit: Edit,
                                  drive: XMPFileWrite.Drive, original: Data?, row: inout Row) -> WriteOutcome {
        let current: Data?
        do {
            current = try XMPFileWrite.read(url, drive: drive)
        } catch {
            row.failed += 1
            row.errors["couldn't read the XMP before writing", default: 0] += 1
            return .refused
        }
        let updated: Data
        do {
            let made = edit == .text ? try XMPEdit.patched(current, rating: rating)
                                     : try XMPEdit.rewritten(current, rating: rating)
            guard let made else { return .unchanged }
            updated = made
        } catch {
            row.refused += 1
            row.errors["\(error)", default: 0] += 1
            return .refused
        }
        // Compared with the photo's XMP from before the test, so drift over
        // many edits is caught too.
        if let problem = XMPEdit.problem(original: original, updated: updated, rating: rating) {
            row.refused += 1
            row.errors["not written: \(problem)", default: 0] += 1
            return .refused
        }
        row.writes += 1
        let r = XMPFileWrite.write(updated, to: url, method: method, drive: drive, replacing: current != nil)
        for s in r.steps { row.steps[s, default: 0] += 1 }
        guard r.ok else {
            row.failed += 1
            row.errors[r.error ?? "write failed", default: 0] += 1
            return r.leftover || r.error?.hasPrefix("refused") == true ? .refused : .done(r.ms)
        }
        guard let back = try? XMPFileWrite.readBack(url, drive: drive) else {
            row.failed += 1
            row.errors["couldn't read it back", default: 0] += 1
            return .done(r.ms)
        }
        guard back == updated else {
            row.failed += 1
            row.errors["read back different bytes", default: 0] += 1
            return .done(r.ms)
        }
        row.verified += 1
        return .done(r.ms)
    }

    // MARK: - Check again (after a replug or relaunch)

    static func recheck(folder: URL, drive: XMPFileWrite.Drive, stored: Stored) -> Recheck {
        var check = Recheck(at: .now, total: stored.expected.count, matched: 0, differing: 0, missing: 0, changedSince: [:])
        for (name, hash) in stored.expected {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let data: Data?
            do { data = try XMPFileWrite.read(url, drive: drive) } catch { check.unreadable = (check.unreadable ?? 0) + 1; continue }
            guard let data else { check.missing += 1; continue }
            if sha256(data) == hash { check.matched += 1 } else { check.differing += 1 }
        }
        let now = snapshot(folder, probe: Array(stored.after.keys))
        for name in Set(now.keys).symmetricDifference(stored.after.keys) where name != "." {
            check.changedSince[category(name), default: 0] += 1
        }
        return check
    }

    // MARK: - Helpers (read-only)

    /// Up to 6 photos: those with an XMP first (half), then without.
    static func pick(in folder: URL) -> [PhotoEntry] {
        pick(names: (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], in: folder)
    }

    private static func pick(names: [String], in folder: URL) -> [PhotoEntry] {
        var raw: [String: URL] = [:], preview: [String: URL] = [:], xmp: Set<String> = []
        for name in names where !name.hasPrefix(".") {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let stem = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "arw": raw[stem] = url
            case "hif", "heif", "heic": preview[stem] = url
            case "jpg", "jpeg": if preview[stem] == nil { preview[stem] = url }
            case "xmp": xmp.insert(stem)
            default: break
            }
        }
        let entries = preview.keys.sorted().map { PhotoEntry(rawURL: raw[$0], previewURL: preview[$0]!, stem: $0) }
        let with = entries.filter { xmp.contains($0.stem) }
        let without = entries.filter { !xmp.contains($0.stem) }
        let half = maxPhotos / 2
        let a = Array(with.prefix(max(half, maxPhotos - without.count)))
        let b = Array(without.prefix(maxPhotos - a.count))
        return a + b
    }

    static func exists(_ url: URL) -> Bool {
        var s = stat()
        return lstat(url.path, &s) == 0
    }

    /// Name → "size mtime [xattrs]" for the folder and everything directly
    /// in it, plus any of `probe` (names looked up one by one) that exist.
    static func snapshot(_ folder: URL, probe: [String] = []) -> [String: String] {
        var out: [String: String] = [:]
        func record(_ url: URL, _ name: String) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return }
            let size = (a[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            out[name] = "\(size) \(mtime) [\(xattrNames(url).joined(separator: ","))]"
        }
        record(folder, ".")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            record(folder.appending(path: name), name)
        }
        for name in probe where out[name] == nil {
            record(folder.appending(path: name, directoryHint: .notDirectory), name)
        }
        return out
    }

    static func xattrNames(_ url: URL) -> [String] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: size)
        guard listxattr(url.path, &buf, size, XATTR_NOFOLLOW) == size else { return [] }
        return buf.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }.sorted()
    }

    private static func xattrs(field: String?) -> [String] {
        guard let field, let open = field.lastIndex(of: "["), field.hasSuffix("]") else { return [] }
        return field[field.index(after: open) ..< field.index(before: field.endIndex)]
            .split(separator: ",").map(String.init)
    }

    /// The kind of an unexpected name, for the report (never the name).
    static func category(_ name: String) -> String {
        if name.hasPrefix("._") { return "._ (AppleDouble) files" }
        if name.hasSuffix(XMPFileWrite.tempSuffix) { return "PhotoX temp files (.photox-next)" }
        if name.hasPrefix(".dat.nosync") { return "Foundation temp files (.dat.nosync…)" }
        if name == ".TemporaryItems" { return ".TemporaryItems folder" }
        if name.hasPrefix(".") { return "other hidden files" }
        if name.lowercased().hasSuffix(".xmp") { return "other .xmp files" }
        return "other files"
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Rows written from `concurrentPerform`, one slot per iteration.
private final class UnsafeRows: @unchecked Sendable {
    private var rows: [XMPTest.Row?]
    private let lock = NSLock()
    init(count: Int) { rows = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ row: XMPTest.Row) { lock.withLock { rows[i] = row } }
    var values: [XMPTest.Row] { lock.withLock { rows.compactMap { $0 } } }
}

extension XMPTest.Result {
    var lines: [String] {
        var out = ["XMP test (folder \(folderHash), \(fsType ?? "?")): \(outcome) · \(photos) photos, \(photosWithXMP) had an XMP"
                   + (byKnownNames ? " · FOLDER LISTED EMPTY: photos found by the sample's file names; folder check covers known names only" : "")]
        for r in rows {
            var line = "  \(r.method.rawValue) + \(r.edit.rawValue): \(r.verified)/\(r.writes) verified"
            if r.failed > 0 { line += ", \(r.failed) failed" }
            if r.refused > 0 { line += ", \(r.refused) refused" }
            line += " · p50 \(r.ms.p50) p95 \(r.ms.p95) max \(r.ms.max) ms"
            let unusual = r.steps.keys.filter { !$0.hasSuffix(" ok") }.sorted()
            if !unusual.isEmpty { line += " · " + unusual.map { "\($0) ×\(r.steps[$0]!)" }.joined(separator: ", ") }
            if !r.errors.isEmpty { line += " · " + r.errors.keys.sorted().map { "\($0) ×\(r.errors[$0]!)" }.joined(separator: "; ") }
            out.append(line)
        }
        if let bench { out += bench.lines }
        out.append("  burst: \(burst) · at once: \(parallel) · \(restore)\(createdSidecars > 0 ? " · \(createdSidecars) new sidecars kept (no rating)" : "")")
        let extra = unexpected.keys.sorted().map { "\($0) ×\(unexpected[$0]!)" }
        out.append("  other changes in the folder: \(extra.isEmpty ? "none" : extra.joined(separator: ", ")) · photos changed \(originalsChanged) · other XMPs changed \(otherXMPChanged)"
                   + (xattrsAdded.isEmpty ? "" : " · new attributes on XMPs: " + xattrsAdded.keys.sorted().joined(separator: ", ")))
        if let c = recheck {
            let since = c.changedSince.keys.sorted().map { "\($0) ×\(c.changedSince[$0]!)" }
            out.append("  checked again \(ISO8601DateFormatter().string(from: c.at)): \(c.matched)/\(c.total) as expected, \(c.differing) different, \(c.missing) missing\((c.unreadable ?? 0) > 0 ? ", \(c.unreadable!) unreadable" : "") · changed since: \(since.isEmpty ? "nothing" : since.joined(separator: ", "))")
        }
        return out
    }
}
