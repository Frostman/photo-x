import Foundation
import PhotoXFiles
import PhotoXModel

/// Labs' listing check (read-only): does the folder list every file, every
/// time? A tester's share showed lone ARWs whose JPGs were there, so the
/// listing is suspect. Lists the folder several times the way opening it
/// does (`readdir`), once through `FileManager`, and asks for a few lone
/// ARWs' `<stem>.JPG` / `.HIF` by name. Only lists and looks up; reads no
/// file and writes nothing. The report holds counts, never file names.
public enum ListingCheck {
    /// `readdir` passes.
    public static let passes = 3
    /// Lone ARWs asked for by name, at most.
    public static let probeLimit = 100
    /// Names asked for per lone ARW (as Sony cameras write them).
    static let probeExtensions = ["JPG", "HIF"]

    /// One `readdir` entry.
    public struct Entry: Sendable, Hashable {
        public var name: String
        /// The file's ID as the listing gives it (`d_ino`).
        public var fileID: UInt64
        public init(name: String, fileID: UInt64) {
            self.name = name
            self.fileID = fileID
        }
    }

    public struct Report: Sendable, Equatable {
        /// Entries in each `readdir` pass (hidden files left out).
        public var passCounts: [Int] = []
        /// Entries `FileManager` listed; nil when it failed.
        public var fileManagerCount: Int?
        /// Names in any listing.
        public var allNames = 0
        /// Names some `readdir` pass left out.
        public var missingFromSomePass = 0
        /// Names only `FileManager` listed.
        public var onlyFileManager = 0
        /// Entries of the first pass whose file ID another entry shares.
        /// (`readdir` itself skips entries with file ID 0; those show up as
        /// files only FileManager lists or only a lookup finds.)
        public var sharedFileIDs = 0
        /// Files found outside `readdir` (only FileManager listed them, or
        /// only a lookup by name found them) whose `stat` file ID is 0.
        public var zeroFileIDs = 0
        /// Names the same `readdir` pass returned twice.
        public var duplicates = 0
        /// Files by kind, over all listings.
        public var raws = 0, compressed = 0, sidecars = 0, others = 0
        /// Photos with an ARW and no HIF/JPG listed, and the reverse.
        public var loneRAWs = 0, loneCompressed = 0
        /// Lone ARWs asked for by name, and how many of them have a HIF/JPG
        /// that answers although no listing showed it.
        public var probed = 0, foundUnlisted = 0

        public init() {}

        /// Whether the listings disagree or missed a file.
        public var suspicious: Bool {
            Set(passCounts).count > 1 || missingFromSomePass > 0 || onlyFileManager > 0 || duplicates > 0
                || (fileManagerCount.map { $0 != passCounts.first } ?? false) || foundUnlisted > 0
        }

        public var text: String {
            var lines: [String] = []
            lines.append("readdir, \(passCounts.count) times: " + passCounts.map { $0.formatted() }.joined(separator: ", ") + " files")
            lines.append("FileManager: " + (fileManagerCount.map { "\($0.formatted()) files" } ?? "failed"))
            lines.append("In any listing: \(allNames.formatted()) (ARW \(raws.formatted()), HIF/JPG \(compressed.formatted()), "
                + "XMP \(sidecars.formatted()), other \(others.formatted()))")
            if missingFromSomePass > 0 { lines.append("Left out by some readdir passes: \(missingFromSomePass.formatted())") }
            if onlyFileManager > 0 { lines.append("Listed only by FileManager: \(onlyFileManager.formatted())") }
            if duplicates > 0 { lines.append("Listed twice in one readdir pass: \(duplicates.formatted())") }
            lines.append("File IDs: \(sharedFileIDs.formatted()) shared; files readdir missed with ID 0: \(zeroFileIDs.formatted())")
            lines.append("ARW without HIF/JPG: \(loneRAWs.formatted()); HIF/JPG without ARW: \(loneCompressed.formatted())")
            if probed > 0 {
                lines.append("Of \(probed.formatted()) lone ARWs, \(foundUnlisted.formatted()) have a HIF/JPG that no listing showed")
            }
            lines.append(suspicious ? "The listings disagree or miss files." : "The listings agree.")
            return lines.joined(separator: "\n")
        }
    }

    /// Lists `folder` (the caller holds its access) and probes it. Slow on a
    /// share; run it off the main thread.
    public static func run(_ folder: URL) -> Result<Report, FileSystemError> {
        var listings: [[Entry]] = []
        for _ in 0 ..< passes {
            switch list(folder) {
            case .success(let entries): listings.append(entries)
            case .failure(let error): return .failure(error)
            }
        }
        let fileManager = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter(isVisible)
        return .success(analyze(listings, fileManager: fileManager) { name in
            var info = stat()
            return stat(folder.appending(path: name).path, &info) == 0 ? UInt64(info.st_ino) : nil
        })
    }

    /// The report for these listings; `lookUp` finds a file by name and
    /// gives its file ID (nil: no such file).
    public static func analyze(_ listings: [[Entry]], fileManager: [String]?, lookUp: (String) -> UInt64?) -> Report {
        var r = Report()
        r.passCounts = listings.map(\.count)
        r.fileManagerCount = fileManager?.count
        let passNames = listings.map { Set($0.map(\.name)) }
        let readdirNames = passNames.reduce(into: Set<String>()) { $0.formUnion($1) }
        let fileManagerNames = Set(fileManager ?? [])
        let all = readdirNames.union(fileManagerNames)
        r.allNames = all.count
        r.missingFromSomePass = readdirNames.count { name in passNames.contains { !$0.contains(name) } }
        let onlyFileManager = fileManagerNames.subtracting(readdirNames)
        r.onlyFileManager = onlyFileManager.count
        r.duplicates = listings.map { $0.count - Set($0.map(\.name)).count }.max() ?? 0
        // Bounded like the probe: a few stats, not one per file.
        for name in onlyFileManager.sorted().prefix(probeLimit) where lookUp(name) == 0 { r.zeroFileIDs += 1 }

        if let first = listings.first {
            var byID: [UInt64: Int] = [:]
            for e in first where e.fileID != 0 { byID[e.fileID, default: 0] += 1 }
            r.sharedFileIDs = byID.values.filter { $0 > 1 }.reduce(0, +)
        }

        var rawStems: [String: String] = [:]
        var compressedStems = Set<String>()
        for name in all {
            switch PhotoFile.Role(fileName: name) {
            case .raw?:
                r.raws += 1
                rawStems[stem(name).lowercased()] = stem(name)
            case .compressed?:
                r.compressed += 1
                compressedStems.insert(stem(name).lowercased())
            case .sidecar?: r.sidecars += 1
            default: r.others += 1
            }
        }
        let lone = rawStems.filter { !compressedStems.contains($0.key) }.values.sorted()
        r.loneRAWs = lone.count
        r.loneCompressed = compressedStems.subtracting(rawStems.keys).count
        for s in lone.prefix(probeLimit) {
            r.probed += 1
            let ids = probeExtensions.compactMap { lookUp("\(s).\($0)") }
            if let id = ids.first {
                r.foundUnlisted += 1
                if id == 0 { r.zeroFileIDs += 1 }
            }
        }
        return r
    }

    static func isVisible(_ name: String) -> Bool { !name.hasPrefix(".") && !name.isEmpty }

    private static func stem(_ name: String) -> String {
        name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
    }

    /// One `readdir` pass, as `LocalFileSystem.names` lists, with file IDs.
    static func list(_ folder: URL) -> Result<[Entry], FileSystemError> {
        guard let dir = opendir(folder.path) else {
            return .failure(FileSystemError(.list, name: folder.lastPathComponent, code: errno))
        }
        defer { closedir(dir) }
        var entries: [Entry] = []
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { return .failure(FileSystemError(.list, name: folder.lastPathComponent, code: errno)) }
                return .success(entries)
            }
            let length = Int(entry.pointee.d_namlen)
            let base = UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \.d_name)!
            let name = String(decoding: UnsafeRawBufferPointer(start: base, count: length), as: UTF8.self)
            if name != ".", name != "..", isVisible(name) {
                entries.append(Entry(name: name, fileID: UInt64(entry.pointee.d_ino)))
            }
        }
    }
}
