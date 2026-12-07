import Darwin
import Foundation

/// "Diagnose folder": read-only facts about a picked folder for when it
/// lists empty or won't take writes (a NAS share through the Files app):
/// every way of listing it, each tried three times; the mount (filesystem,
/// read-only, volume ID) and what the volume says it supports; and,
/// optionally, a direct lookup of one file name the user types (stat + a
/// 256 KB read), to see whether files are reachable even when listings are
/// empty. Writes nothing anywhere near the folder. No names or paths in the
/// result: counts, flags and error codes only.
struct FolderDiagnostics: Codable, Sendable {
    struct Listing: Codable, Sendable {
        var method: String
        /// Seconds after the first try (0, 1, 3).
        var after: Int
        var entries: Int
        var hif = 0
        var jpg = 0
        var arw = 0
        var xmp = 0
        var hidden = 0
        var other = 0
        var ms: Double
        var error: String?
    }

    var at: Date
    var folderHash: String
    var volume: VolumeIdentity
    var fsType: String?
    /// statfs flags that matter here (read-only, local, …).
    var mountFlags: [String] = []
    /// Hash of the mount source (server and share), to tell mounts apart.
    var mountSourceHash: String?
    /// The mount source and mount point with every name replaced by `x`
    /// (e.g. `//x@x/x`): their form, without the names.
    var mountSourceShape: String?
    var mountPointShape: String?
    /// Mobile M1 step 0: the folder's path inside its volume (from the mount
    /// point), hashed. The M1 journal keys pending scores by volume identity
    /// + this path, so it must stay the same across replug and reconnect.
    var relativePathHash: String?
    /// Folder levels below the volume root (0 = the volume root itself).
    var relativeDepth: Int?
    /// Whether URL's own volume root (`volumeURLKey`) is the statfs mount point.
    var volumeURLMatchesMount: Bool?
    /// Whether the path came back already in NFC (precomposed) form. The hash
    /// is taken over NFC, so an NFD path after a reconnect still matches.
    var relativePathWasNFC: Bool?
    /// statfs on the folder worked (false: none of the mount facts exist).
    var statfsOK: Bool?
    /// What the volume says about itself (read-only, renaming support, …).
    var volumeFacts: [String: String] = [:]
    var listings: [Listing] = []
    /// Direct lookup of a typed file name; nil when none was given.
    var namedLookup: String?
    /// The sample's file names (bundled golden data) looked up one by one:
    /// "found by name" even when every listing is empty, plus a few reads.
    var knownLookups: String?
    /// Whether "Write XMP" could work on this folder (it needs a volume ID).
    var writes: String = ""

    static let methods = ["names", "urls+keys", "enumerator", "readdir", "coordinated"]

    static func run(folder: URL, folderHash: String, name: String?, known: [String] = [], cancel: CancelFlag) -> FolderDiagnostics {
        var d = FolderDiagnostics(at: .now, folderHash: folderHash, volume: .of(folder))
        var s = statfs()
        if statfs(folder.path, &s) == 0 {
            d.fsType = withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let source = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            d.mountSourceHash = privacyHash(source)
            d.mountSourceShape = shape(source)
            let point = withUnsafeBytes(of: &s.f_mntonname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            d.mountPointShape = shape(point)
            d.statfsOK = true
            (d.relativePathHash, d.relativeDepth, d.relativePathWasNFC) = relativePath(of: folder, mountPoint: point)
            if let root = (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume {
                d.volumeURLMatchesMount = canonical(root.path) == canonical(point)
            }
            let flags: [(UInt32, String)] = [(UInt32(MNT_RDONLY), "read-only"), (UInt32(MNT_LOCAL), "local"),
                                             (UInt32(MNT_DONTBROWSE), "dont-browse"), (UInt32(MNT_JOURNALED), "journaled"),
                                             (UInt32(MNT_QUARANTINE), "quarantine"), (UInt32(MNT_NOSUID), "nosuid")]
            d.mountFlags = flags.filter { s.f_flags & $0.0 != 0 }.map(\.1)
        } else {
            d.statfsOK = false
            d.mountFlags = ["statfs errno \(errno)"]
        }
        let keys: [(URLResourceKey, String)] = [
            (.volumeIsReadOnlyKey, "readOnly"), (.volumeSupportsRenamingKey, "renaming"),
            (.volumeSupportsExclusiveRenamingKey, "exclusiveRenaming"), (.volumeSupportsSwapRenamingKey, "swapRenaming"),
            (.volumeSupportsFileCloningKey, "cloning"), (.volumeIsBrowsableKey, "browsable"),
            (.volumeSupportsCasePreservedNamesKey, "casePreserved"), (.volumeSupportsCaseSensitiveNamesKey, "caseSensitive"),
        ]
        // A fresh URL: resource values are cached per URL instance.
        let fresh = URL(fileURLWithPath: folder.path, isDirectory: true)
        if let v = try? fresh.resourceValues(forKeys: Set(keys.map(\.0))) {
            for (key, name) in keys {
                if let b = v.allValues[key] as? Bool { d.volumeFacts[name] = b ? "yes" : "no" }
            }
        }
        d.writes = d.volume.identity == nil
            ? "no volume ID and not a network share: Write XMP is refused on this folder"
            : d.volume.uuidHash == nil ? "network share, identified by its server and share: Write XMP can be turned on"
            : "volume ID present: Write XMP can be turned on"

        for after in [0, 1, 3] where !cancel.isSet {
            if after > 0 { Thread.sleep(forTimeInterval: after == 1 ? 1 : 2) }
            for method in methods where !cancel.isSet {
                d.listings.append(list(folder, method: method, after: after, cancel: cancel))
            }
        }
        if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !cancel.isSet {
            d.namedLookup = lookup(folder, name: name)
        }
        if !known.isEmpty, !cancel.isSet {
            var found: [String] = []
            for n in known where !cancel.isSet {
                var st = stat()
                if lstat(folder.appending(path: n, directoryHint: .notDirectory).path, &st) == 0 { found.append(n) }
            }
            let images = known.filter { !$0.lowercased().hasSuffix(".xmp") }
            let xmps = known.count - images.count
            let foundXMP = found.filter { $0.lowercased().hasSuffix(".xmp") }.count
            let heads = found.filter { $0.uppercased().hasSuffix(".HIF") }.prefix(5)
                .map { lookup(folder, name: $0) }.filter { $0.hasSuffix("bytes ok") }.count
            d.knownLookups = "\(found.count - foundXMP)/\(images.count) sample photos and \(foundXMP)/\(xmps) XMPs found by name · \(heads)/\(min(5, found.filter { $0.uppercased().hasSuffix(".HIF") }.count)) HIF heads read"
        }
        return d
    }

    private static func list(_ folder: URL, method: String, after: Int, cancel: CancelFlag) -> Listing {
        let clock = ContinuousClock()
        let start = clock.now
        var names: [String] = []
        var error: String?
        let fm = FileManager.default
        do {
            switch method {
            case "names":
                names = try fm.contentsOfDirectory(atPath: folder.path)
            case "urls+keys":
                names = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                   options: []).map(\.lastPathComponent)
            case "enumerator":
                var failure: Error?
                guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: nil,
                                            options: [.skipsSubdirectoryDescendants], errorHandler: { _, err in failure = err; return true })
                else { throw CocoaError(.fileReadUnknown) }
                while let url = e.nextObject() as? URL { names.append(url.lastPathComponent) }
                if let failure { throw failure }
            case "readdir":
                guard let dir = opendir(folder.path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                defer { closedir(dir) }
                while true {
                    // readdir returns nil both at the end and on an error: errno tells them apart.
                    errno = 0
                    guard let entry = readdir(dir) else {
                        if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        break
                    }
                    let n = withUnsafeBytes(of: entry.pointee.d_name) {
                        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
                    }
                    if n != ".", n != ".." { names.append(n) }
                }
            case "coordinated":
                // A coordinated read asks the Files provider to bring the
                // folder up to date before listing it. Reading only, and
                // without asking other apps to save their changes first.
                // A stalled share would block forever: give up after 10 s
                // or on Close.
                var coordinationError: NSError?
                var inner: Error?
                let coordinator = NSFileCoordinator(filePresenter: nil)
                let done = CancelFlag()
                DispatchQueue.global().async {
                    let deadline = Date().addingTimeInterval(10)
                    while !done.isSet {
                        if cancel.isSet || Date() > deadline { coordinator.cancel(); return }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                }
                coordinator.coordinate(readingItemAt: folder, options: [.withoutChanges], error: &coordinationError) { url in
                    do { names = try fm.contentsOfDirectory(atPath: url.path) } catch { inner = error }
                }
                done.set()
                if let e = coordinationError ?? inner { throw e }
            default:
                break
            }
        } catch let e {
            error = FolderStore.describe(e)
        }
        var l = Listing(method: method, after: after, entries: names.count,
                        ms: ((clock.now - start) / .milliseconds(1) * 100).rounded() / 100, error: error)
        for n in names {
            if n.hasPrefix(".") { l.hidden += 1; continue }
            switch (n as NSString).pathExtension.lowercased() {
            case "hif", "heif", "heic": l.hif += 1
            case "jpg", "jpeg": l.jpg += 1
            case "arw": l.arw += 1
            case "xmp": l.xmp += 1
            default: l.other += 1
            }
        }
        return l
    }

    /// stat + a 256 KB read of one named file. Result text has no name.
    private static func lookup(_ folder: URL, name: String) -> String {
        guard !name.contains("/"), name != ".", name != ".." else { return "a file name in this folder, please" }
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return "stat errno \(errno)" }
        // Only regular files are opened (a FIFO or device could block).
        guard (st.st_mode & S_IFMT) == S_IFREG else { return "stat ok · not a regular file, not opened" }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "stat ok (\(st.st_size) bytes) · open failed" }
        defer { try? handle.close() }
        do {
            let data = try handle.read(upToCount: 256 * 1024) ?? Data()
            return "stat ok (\(st.st_size) bytes) · read \(data.count) bytes ok"
        } catch {
            return "stat ok (\(st.st_size) bytes) · read failed: \(FolderStore.describe(error))"
        }
    }

    /// `/private/var/…` and `/var/…` name the same place; compare without it.
    static func canonical(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        if p.hasPrefix("/private/") { p.removeFirst("/private".count) }
        return p.hasSuffix("/") && p.count > 1 ? String(p.dropLast()) : p
    }

    /// Hash (over the NFC form), depth and NFC-ness of the folder's path below
    /// the mount point; nils when the folder doesn't sit under it.
    static func relativePath(of folder: URL, mountPoint: String) -> (String?, Int?, Bool?) {
        let f = canonical(folder.path)
        let m = canonical(mountPoint)
        guard f == m || f.hasPrefix(m == "/" ? "/" : m + "/") else { return (nil, nil, nil) }
        let rel = f == m ? "" : String(f.dropFirst(m == "/" ? 1 : m.count + 1))
        let depth = rel.isEmpty ? 0 : rel.split(separator: "/").count
        let nfc = rel.precomposedStringWithCanonicalMapping
        return (privacyHash(nfc), depth, Array(rel.utf8) == Array(nfc.utf8))
    }

    /// Every run of characters other than the separators `/`, `:`, `@` and
    /// `.` becomes `x` (any alphabet, spaces too). No names survive.
    static func shape(_ s: String) -> String {
        s.replacingOccurrences(of: #"[^/:@.]+"#, with: "x", options: .regularExpression)
    }

    var lines: [String] {
        var out = ["Folder diagnostics (folder \(folderHash)): \(fsType ?? "?") · \(mountFlags.isEmpty ? "no flags" : mountFlags.joined(separator: ", ")) · mount \(mountSourceHash ?? "?") · vol \(volume.identity ?? "none") · \(writes)"]
        out.append("  mount source \(mountSourceShape ?? "?") · mounted at \(mountPointShape ?? "?")")
        // Diagnostics saved by builds before step 0 have none of these fields: skip the line.
        if let statfsOK {
            let rel = !statfsOK ? "path in volume: unknown (statfs failed)"
                : relativePathHash.map { "path in volume \($0) (depth \(relativeDepth ?? -1), \(relativePathWasNFC == true ? "NFC" : "not NFC"))" }
                ?? "path in volume: not under the mount point"
            let root = volumeURLMatchesMount.map { $0 ? "volume URL = mount point" : "volume URL ≠ mount point" } ?? "no volume URL"
            out.append("  \(rel) · \(root)")
        }
        if !volumeFacts.isEmpty {
            out.append("  volume: " + volumeFacts.keys.sorted().map { "\($0) \(volumeFacts[$0]!)" }.joined(separator: ", "))
        }
        for l in listings {
            let counts = "\(l.entries) entries (\(l.hif) HIF, \(l.jpg) JPG, \(l.arw) ARW, \(l.xmp) XMP, \(l.hidden) hidden, \(l.other) other)"
            out.append("  +\(l.after) s \(l.method): \(counts)\(l.error.map { " · ERROR \($0)" } ?? "") · \(l.ms) ms")
        }
        if let namedLookup { out.append("  named file: \(namedLookup)") }
        if let knownLookups { out.append("  by name: \(knownLookups)") }
        return out
    }
}
