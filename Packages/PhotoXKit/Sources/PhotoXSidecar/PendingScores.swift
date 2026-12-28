import CryptoKit
import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel

/// What identifies the photo a pending score belongs to, beyond its
/// folder and name: after a card is reformatted or the camera's numbering
/// resets, another photo can have the same name.
public struct PhotoCheck: Sendable, Hashable, Codable {
    public var captureTime: CaptureTime?
    /// Size of the photo's main image file (RAW, else HIF/JPG);
    /// `unknownSize` when the photo couldn't be identified.
    public var imageSize: Int64
    /// A video clip's own ID (`ClipInfo.clipID`), when its file has one: two
    /// clips can have one size to the byte, and their times are whole seconds.
    public var clipID: String?

    public init(captureTime: CaptureTime?, imageSize: Int64, clipID: String? = nil) {
        self.captureTime = captureTime
        self.imageSize = imageSize
        self.clipID = clipID
    }

    /// `imageSize` of a photo whose main image's size or header couldn't
    /// be read: only its capture time, if known, can tell it apart from
    /// another photo with its name.
    public static let unknownSize: Int64 = -1

    /// False when the photo couldn't be fully identified (`unknownSize`). A
    /// size of 0 isn't a known size either: earlier builds recorded 0 when
    /// the lookup failed, and a photo file is never empty.
    public var isKnown: Bool { imageSize > 0 }

    /// Whether this and `other` are the same photo; nil when that isn't
    /// certain. Different when either measure known on both sides differs.
    /// The same only when both are known on both sides and equal: the main
    /// file's size alone isn't enough (a camera's uncompressed RAW files all
    /// have one size), nor is the capture time alone. Anything an earlier
    /// session's change is written to by itself must be the same for
    /// certain; otherwise the user is asked (owner's rule).
    public func sameAs(_ other: PhotoCheck) -> Bool? {
        if isKnown, other.isKnown, imageSize != other.imageSize { return false }
        if let mine = captureTime, let theirs = other.captureTime, mine != theirs { return false }
        if let mine = clipID, let theirs = other.clipID, mine != theirs { return false }
        guard isKnown, other.isKnown, captureTime != nil, other.captureTime != nil else { return nil }
        return true
    }

    /// Whether a change made for this one can join `other`'s: the same check,
    /// or the same photo for certain (a clip's ID can be missing on one
    /// side: an earlier build's record has none).
    func joins(_ other: PhotoCheck) -> Bool { self == other || sameAs(other) == true }
}

/// One photo's score changes that aren't confirmed on disk yet.
public struct PendingScore: Sendable, Equatable, Codable {
    public var location: SidecarLocation
    public var photo: PhotoCheck
    /// The latest intended value per field.
    public var intent: SidecarIntent
    /// The sidecar fields last verified on disk (or read and shown) for
    /// this photo: replay writes only while the disk still holds these.
    public var baseline: SidecarFields
    public var updated: Date

    public init(location: SidecarLocation, photo: PhotoCheck, intent: SidecarIntent, baseline: SidecarFields, updated: Date) {
        self.location = location
        self.photo = photo
        self.intent = intent
        self.baseline = baseline
        self.updated = updated
    }

    public enum Replay: Sendable, Equatable {
        /// The sidecar already holds the intended values: forget the record.
        case done
        /// The sidecar still holds the baseline: write the intent.
        case write
        /// The sidecar changed meanwhile: ask the user (Apply / Discard).
        case changedElsewhere(onDisk: SidecarFields)
        /// Another photo now has this name: never written; ask the user.
        case differentPhoto
        /// Whether the photo now at this name is the one the change was made
        /// on isn't certain (`PhotoCheck.sameAs`): the file may have changed
        /// or be another photo's, so it's never written; kept until a later
        /// open can tell, or the user discards it.
        case unidentified
    }

    /// What to do with this record when its folder is opened again.
    /// `photo`: the photo now at this name (nil: no such photo).
    public func replay(photo current: PhotoCheck?, onDisk: SidecarFields) -> Replay {
        guard let current else { return .differentPhoto }
        switch photo.sameAs(current) {
        case nil: return .unidentified
        case false?: return .differentPhoto
        case true?: break
        }
        if intent.applied(to: onDisk) == onDisk { return .done }
        if onDisk == baseline { return .write }
        return .changedElsewhere(onDisk: onDisk)
    }
}

extension SidecarIntent: Codable {
    private enum Field: Codable, Equatable {
        case set(String)
        case remove
    }

    private enum CodingKeys: String, CodingKey { case rating, label }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field(_ key: CodingKeys) throws -> String?? {
            switch try c.decodeIfPresent(Field.self, forKey: key) {
            case nil: return nil
            case .set(let v)?: return .some(v)
            case .remove?: return .some(nil)
            }
        }
        self.init(rating: try field(.rating), label: try field(.label))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        func put(_ value: String??, _ key: CodingKeys) throws {
            switch value {
            case nil: break
            case .some(nil): try c.encode(Field.remove, forKey: key)
            case .some(let v?): try c.encode(Field.set(v), forKey: key)
            }
        }
        try put(rating, .rating)
        try put(label, .label)
    }
}

/// The write-ahead journal of score changes not yet confirmed on disk
/// (CLAUDE.md invariant 2 allows it): in the app's own storage, never on a
/// card. A change is recorded and flushed here before its sidecar write is
/// queued; once the write is verified, the record's matching fields go.
///
/// File format: one line per change, `v1 <checksum> <json>`, where the JSON
/// is the photo's whole record (or a removal). The last line per photo
/// wins. A torn last line (the app died mid-append: no newline, and it
/// doesn't read) is cut off the file when it opens. Every other line this
/// build can't read (another version, damage) is kept as it is, never
/// dropped, and makes every record before it uncertain (never written by
/// itself). The file is compacted by an atomic
/// replace once it grows.
public final class PendingScoresJournal {
    public struct Failure: Error, Sendable, Equatable, CustomStringConvertible {
        public let code: Int32
        /// A failed append couldn't be cut back.
        var truncateFailed = false
        /// Saving stopped for this session (`broken`).
        public var stopped = false

        public init(code: Int32) { self.code = code }
        init(code: Int32, truncateFailed: Bool = false, stopped: Bool = false) {
            self.code = code
            self.truncateFailed = truncateFailed
            self.stopped = stopped
        }
        public var description: String {
            stopped ? "PhotoX can’t save changes on this device any more until it’s restarted (a write to its storage failed); restart PhotoX"
                : "couldn't save the change on this device (\(String(cString: strerror(code))))"
        }
    }

    private enum Line: Codable {
        case record(PendingScore)
        case removed(SidecarLocation)
    }

    /// The file (`.file`); none for the other kinds.
    public let url: URL?
    /// Where records are kept: a file (the app), memory only (tests), or
    /// nowhere: a journal
    /// whose file couldn't be opened refuses every change, so none is made
    /// that couldn't be kept.
    private enum Storage { case file(URL), memory, refusing(Failure) }
    private let storage: Storage
    public private(set) var records: [SidecarLocation: PendingScore] = [:]
    /// Lines this build can't read, byte for byte, with their place in the
    /// file's order; carried over on compaction, in place.
    private var foreignLines: [(position: Int, data: Data)] = []
    /// Each record's place in the file's order (its last line's). Compaction
    /// keeps the order of records and unreadable lines, so whatever an
    /// unreadable line did to a record (removed it, in a newer build) still
    /// comes after it.
    private var position: [SidecarLocation: Int] = [:]
    private var nextPosition = 0
    private var lineCount = 0
    private let compactAfter: Int
    /// A compaction's rename may not be durable yet (its folder flush
    /// failed): the next append flushes the folder first, or is refused,
    /// so no change lands in a file the folder may not name after a crash.
    private var folderFlushOwed = false
    /// A failed append couldn't be taken back out of the file, nor the file
    /// rewritten without it: nothing more is saved this session, so the
    /// refused change is the only one that may come back.
    private(set) var broken = false

    /// Why every change is refused, if it is: the file couldn't be opened
    /// (`refusing`), or saving stopped this session (`broken`).
    public var refusal: Failure? {
        if case .refusing(let failure) = storage { return failure }
        return broken ? Failure(code: EIO, stopped: true) : nil
    }
    /// Records were folded at load (one sidecar under two paths): the file
    /// is rewritten with one line per record before anything is appended,
    /// so a folded line can't come back after its record is removed. If
    /// that rewrite fails, the next append first saves the folded records,
    /// then cancels the folded-away paths (`foldedAway`) with removal lines.
    private var mustCompact = false
    private var foldedAway: [SidecarLocation] = []

    /// Opens (or starts) the journal at `url`. Unreadable lines are kept.
    public convenience init(url: URL, compactAfter: Int = 500) throws(Failure) {
        try self.init(url: url, compactAfter: compactAfter, faults: nil)
    }

    /// A journal kept in memory only: changes are recorded as with a file,
    /// and gone when it is. Tests only, never the app (its changes would
    /// be lost at a relaunch).
    package static func inMemory() -> PendingScoresJournal { PendingScoresJournal(storage: .memory) }

    /// A journal that refuses every change with `failure` (its file
    /// couldn't be opened): nothing is made that couldn't be kept.
    public static func refusing(_ failure: Failure) -> PendingScoresJournal { PendingScoresJournal(storage: .refusing(failure)) }

    private init(storage: Storage) {
        url = nil
        self.storage = storage
        compactAfter = .max
    }

    /// `faults`: tests only (`faults`), in place from the load on.
    init(url: URL, compactAfter: Int = 500, faults: ((Step) -> Int32?)?) throws(Failure) {
        self.url = url
        storage = .file(url)
        self.compactAfter = compactAfter
        self.faults = faults
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            data = Data()
        } catch {
            throw Failure(code: EIO)
        }
        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        // A last line without its newline was being written when the app
        // died: never saved, so it's cut off the file now, before the next
        // append could make it a whole line (an unreadable one, which would
        // make every record before it uncertain). If it can't be cut off,
        // the journal doesn't open (rating is off; tried again next launch).
        if !data.isEmpty, data.last != UInt8(ascii: "\n"), let last = lines.last, Self.decode(last) == nil {
            lines.removeLast()
            let keep = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 - data.startIndex + 1 } ?? 0
            try cutTornTail(to: off_t(keep))
        }
        // Lines apply by the exact path they name, as the builds that wrote
        // them did: those kept a folder's records under an old and a new
        // mount path apart (a reconnected share), and a removal at one path
        // never meant the other's.
        struct Exact: Hashable { var volume: VolumeIdentity, folder: URL, name: String }
        func exact(_ l: SidecarLocation) -> Exact { Exact(volume: l.volume, folder: l.folder, name: l.sidecarName) }
        var byPath: [Exact: (record: PendingScore, position: Int)] = [:]
        for (i, line) in lines.enumerated() {
            lineCount += 1
            switch Self.decode(line) {
            case .record(let r)?: byPath[exact(r.location)] = (r, i)
            case .removed(let l)?: byPath[exact(l)] = nil
            case nil: foreignLines.append((i, Data(line)))   // another version, or damaged: kept
            }
        }
        nextPosition = lines.count
        // A record followed by a line this build can't read isn't certain:
        // that line may have changed or removed it (a newer build's line,
        // read by an older one). Its change is left for the user. Marked
        // before the fold below, so a fold with any such part is uncertain
        // too, wherever its newer part is.
        if let last = foreignLines.last?.position {
            for (key, entry) in byPath where entry.position < last {
                var r = entry.record
                r.photo = Self.unmatchable
                byPath[key] = (r, entry.position)
            }
        }
        // Then one record per sidecar, in the file's order (not by the
        // clock, which may have been set back between them).
        for (r, at) in byPath.values.sorted(by: { $0.position < $1.position }) {
            guard let older = records[r.location] else {
                records[r.location] = r
                position[r.location] = at
                continue
            }
            // Equal checks are one photo's, even two that can't be told apart
            // (no size, no capture time): merged, still unidentified. Another
            // photo under the name, or can't tell: neither change is dropped;
            // both are kept under no photo, never written, left for the user
            // to discard.
            let same = older.photo == r.photo || older.photo.sameAs(r.photo) == true
            // Each field's newer change over the older one, from the oldest
            // baseline (what the first change was made over), at the newer
            // line's path. So the rewrite below (or the next append's saved
            // copy, if that rewrite fails) lands where a crash that keeps only
            // part of it still loads as this record: after the older line,
            // at the path that's folded onto, with the same baseline.
            let folded = PendingScore(location: r.location, photo: same ? older.photo : Self.unmatchable,
                                      intent: older.intent.merged(with: r.intent),
                                      baseline: older.baseline, updated: r.updated)
            // Keyed by the path the record names.
            records[older.location] = nil
            records[folded.location] = folded
            position[folded.location] = at
        }
        // Never in a backup: restored onto this device or another, its old
        // records would come back (CLAUDE.md invariant 2: device-local).
        // Files an earlier build made are marked now.
        if !data.isEmpty { Self.excludeFromBackup(url) }
        // Lines at a path no record names any more: the compaction below
        // drops them; if it can't, the next append cancels them.
        // Newest first: the next append cancels them in this order, so a
        // crash partway leaves the oldest, whose baseline the fold keeps.
        foldedAway = byPath.values.sorted { $0.position > $1.position }.map(\.record.location)
            .filter { l in records[l].map { exact($0.location) != exact(l) } ?? false }
        if !foldedAway.isEmpty {
            mustCompact = true
            try? compact()
        }
    }

    /// The check of a record nothing certain is known about (two photos'
    /// changes merged at load, or a record an unreadable line follows): it
    /// never matches a photo (`PhotoCheck.sameAs` is nil).
    static let unmatchable = PhotoCheck(captureTime: nil, imageSize: PhotoCheck.unknownSize)

    // MARK: Changes

    /// Records a score change for one photo and flushes it. Throws if it
    /// can't be saved: then the change must not be applied. Also throws
    /// (`EEXIST`) when the name has a record for another photo: that one is
    /// never merged into nor replaced, only discarded by the user.
    public func record(_ intent: SidecarIntent, at location: SidecarLocation, photo: PhotoCheck,
                       baseline: SidecarFields, now: Date = .now) throws(Failure) {
        let now = Self.saved(now)
        if let earlier = records[location], !earlier.photo.joins(photo) { throw Failure(code: EEXIST) }
        var record = records[location]
            ?? PendingScore(location: location, photo: photo, intent: SidecarIntent(), baseline: baseline, updated: now)
        record.intent = record.intent.merged(with: intent)
        record.updated = now
        try append(.record(record))
        records[location] = record
    }

    /// The sidecar now verifiably holds `onDisk`: fields already matching
    /// are confirmed; the record goes once nothing is left.
    public func confirm(_ location: SidecarLocation, onDisk: SidecarFields, now: Date = .now) throws(Failure) {
        guard var record = records[location] else { return }
        record.intent = record.intent.notYet(on: onDisk)
        record.baseline = onDisk
        record.updated = Self.saved(now)
        if record.intent.isEmpty {
            try remove(location)
        } else {
            try append(.record(record))
            records[location] = record
        }
    }

    /// Sets the photo's pending change to exactly `intent` (empty: removed).
    public func set(_ intent: SidecarIntent, at location: SidecarLocation, photo: PhotoCheck,
                    baseline: SidecarFields, now: Date = .now) throws(Failure) {
        guard !intent.isEmpty else { try remove(location); return }
        // Under the path the record names (as `record`, `confirm` and
        // `remove` write it): a line at the folder's newer path would leave
        // the older one to come back at the next launch, folded into this.
        let earlier = records[location]
        let record = PendingScore(location: earlier?.location ?? location, photo: earlier?.photo ?? photo, intent: intent,
                                  baseline: earlier?.baseline ?? baseline, updated: Self.saved(now))
        try append(.record(record))
        records[location] = record
    }

    /// The user discarded the change (or it was done another way).
    public func remove(_ location: SidecarLocation) throws(Failure) {
        // Under the path the record names (it may be the folder's older
        // one), which is the one any build matches it by.
        guard let stored = records[location]?.location else { return }
        try append(.removed(stored))
        records[location] = nil
    }

    /// Records for one folder on one volume, at any path it was known by
    /// (`SidecarLocation.FolderKey`).
    public func records(in folder: URL, on volume: VolumeIdentity) -> [PendingScore] {
        let key = SidecarLocation.folderKey(folder, volume)
        return records.values.filter { $0.location.folderKey == key }
            .sorted { $0.location.sidecarName < $1.location.sidecarName }
    }

    // MARK: File

    /// Times as the file keeps them (milliseconds), so a reopened journal
    /// equals the one that wrote it.
    private static func saved(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    private static func checksum(_ json: Substring) -> String {
        SHA256.hash(data: Data(json.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ bytes: some Collection<UInt8>) -> Line? {
        guard let line = String(bytes: bytes, encoding: .utf8) else { return nil }
        let parts = line.split(separator: " ", maxSplits: 2)
        guard parts.count == 3, parts[0] == "v1", parts[1] == checksum(parts[2]) else { return nil }
        return try? JSONDecoder.journal.decode(Line.self, from: Data(parts[2].utf8))
    }

    private static func encode(_ line: Line) throws(Failure) -> String {
        guard let data = try? JSONEncoder.journal.encode(line) else { throw Failure(code: EINVAL) }
        let json = String(decoding: data, as: UTF8.self)
        return "v1 \(checksum(Substring(json))) \(json)\n"
    }

    /// The file steps a test can make fail (`faults`).
    enum Step: Sendable { case appendWrite, appendFlush, truncate, folderSync, compactWrite, compactRename }
    /// Tests only: an errno to fail `step` with (nil: go ahead). Called
    /// just before the step, so a test can also look at the file then.
    var faults: ((Step) -> Int32?)?

    private func fault(_ step: Step) -> Int32? { faults?(step) }

    private func append(_ line: Line) throws(Failure) {
        let url: URL
        switch storage {
        case .file(let u): url = u
        case .memory: return
        case .refusing(let failure): throw failure
        }
        if broken { throw Failure(code: EIO, stopped: true) }
        // Compaction rewrites only what's already saved; the new line is
        // then appended like any other.
        // Compact once the file holds about twice what's live; a failed
        // compaction leaves the old file intact, so the append goes ahead.
        if mustCompact || lineCount >= max(compactAfter, 2 * (records.count + foreignLines.count)) { try? compact() }
        // Still uncompacted after a fold: in the same write, before the new
        // line, the records the folded-away paths were folded into are saved
        // as kept here (the file doesn't hold them yet), then those paths'
        // lines are cancelled. In that order, any part of the write that
        // survives (a torn append) loads as the same records.
        var lines: [Line] = []
        // The folded-away paths' cancellations: they don't remove the
        // record (it's kept at another path), so its place stays.
        var cancellations = 0
        if mustCompact {
            var saved: Set<SidecarLocation> = []
            for l in foldedAway {
                if let kept = records[l], saved.insert(kept.location).inserted { lines.append(.record(kept)) }
            }
            lines += foldedAway.map { .removed($0) }
            cancellations = foldedAway.count
        }
        lines.append(line)
        var text = ""
        for l in lines { text += try Self.encode(l) }
        do {
            try appendDurably(Data(text.utf8), to: url)
        } catch {
            if error.truncateFailed {
                // The refused lines couldn't be cut back off and may be in
                // the file whole, to come back at the next launch: rewrite it
                // from what's saved. If even that fails, save nothing more.
                do {
                    try compact()
                    // Until the folder names the rewritten file durably, the
                    // old one (with the refused lines) may come back.
                    if folderFlushOwed {
                        try syncFolder(url.deletingLastPathComponent())
                        folderFlushOwed = false
                    }
                } catch {
                    broken = true
                }
            }
            throw error
        }
        lineCount += lines.count
        let firstCancellation = lines.count - 1 - cancellations
        for (i, l) in lines.enumerated() {
            switch l {
            case .record(let r): position[r.location] = nextPosition
            case .removed(let l): if !(firstCancellation ..< lines.count - 1).contains(i) { position[l] = nil }
            }
            nextPosition += 1
        }
        if mustCompact {
            mustCompact = false
            foldedAway = []
        }
    }

    /// Rewrites the file with one line per record (plus kept lines this
    /// build can't read), through a temp file, flush and rename.
    private func compact() throws(Failure) {
        guard case .file(let url) = storage else { return }
        // In the file's order: records and unreadable lines keep their places.
        var items: [(position: Int, data: Data)] = foreignLines.map { ($0.position, $0.data + Data("\n".utf8)) }
        for r in records.values {
            items.append((position[r.location] ?? nextPosition, Data(try Self.encode(.record(r)).utf8)))
        }
        var data = Data()
        for item in items.sorted(by: { $0.position < $1.position }) { data += item.data }
        let temp = url.deletingLastPathComponent().appending(path: "." + url.lastPathComponent + ".compact")
        try writeNew(data, to: temp)
        // Marked before it replaces the file, so the journal is never unmarked.
        Self.excludeFromBackup(temp)
        if let e = fault(.compactRename) { throw Failure(code: e) }
        guard rename(temp.path, url.path) == 0 else { throw Failure(code: errno) }
        // Old or new, the file holds every saved record, so a failed folder
        // flush loses nothing yet; the next append owes it (`folderFlushOwed`).
        folderFlushOwed = (try? syncFolder(url.deletingLastPathComponent())) == nil
        lineCount = foreignLines.count + records.count
        mustCompact = false
        foldedAway = []
    }

    /// `F_FULLFSYNC`; plain `fsync` only where it isn't supported.
    private static func flush(_ fd: Int32) -> Int32 {
        if fcntl(fd, F_FULLFSYNC) == 0 { return 0 }
        let e = errno
        guard e == ENOTSUP || e == EINVAL || e == ENOTTY else { return e }
        return fsync(fd) == 0 ? 0 : errno
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Int32? {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                if n == 0 { return EIO }
                offset += n
            }
            return nil
        }
    }

    /// Appends and flushes; on any failure cuts the file back to its old
    /// length, so a refused change leaves nothing behind.
    private func appendDurably(_ data: Data, to url: URL) throws(Failure) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure(code: errno) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure(code: errno) }
        let oldSize = info.st_size
        // A new file is marked before anything is saved in it.
        if oldSize == 0 { Self.excludeFromBackup(url) }
        // Whatever left the file mid-line (a torn append, any cause), the
        // new line starts on a line of its own.
        var data = data
        if oldSize > 0 {
            var last: UInt8 = 0
            let n = pread(fd, &last, 1, oldSize - 1)
            guard n == 1 else { throw Failure(code: n < 0 ? errno : EIO) }
            if last != UInt8(ascii: "\n") { data = Data("\n".utf8) + data }
        }
        // The file's name must be durable before a change lands in it.
        if folderFlushOwed {
            try syncFolder(folder)
            folderFlushOwed = false
        }
        var failure = fault(.appendWrite) ?? Self.writeAll(fd, data)
        if failure == nil {
            let e = fault(.appendFlush) ?? Self.flush(fd)
            if e != 0 { failure = e }
        }
        if let failure {
            throw Failure(code: failure, truncateFailed: !cutBack(fd, to: oldSize))
        }
        // A new file is durable only once its folder entry is; if that
        // flush fails, take the line back out so a refused change can't
        // come back after a relaunch.
        if oldSize == 0 {
            do {
                try syncFolder(folder)
            } catch {
                throw Failure(code: error.code, truncateFailed: !cutBack(fd, to: 0))
            }
        }
    }

    /// Cuts the file to `size` (a torn last line off) and flushes it.
    private func cutTornTail(to size: off_t) throws(Failure) {
        guard case .file(let url) = storage else { return }
        let fd = open(url.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw Failure(code: errno) }
        defer { close(fd) }
        guard cutBack(fd, to: size) else { throw Failure(code: EIO) }
    }

    /// Cuts a failed append back off the file; false if that failed.
    private func cutBack(_ fd: Int32, to size: off_t) -> Bool {
        fault(.truncate) == nil && ftruncate(fd, size) == 0 && Self.flush(fd) == 0
    }

    /// Marks the journal file to be left out of backups (best effort: a
    /// file that can't be marked is still the device's own journal).
    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Writes a fresh file (replacing any stale one) and flushes it.
    private func writeNew(_ data: Data, to url: URL) throws(Failure) {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure(code: errno) }
        defer { close(fd) }
        if let e = fault(.compactWrite) ?? Self.writeAll(fd, data) { throw Failure(code: e) }
        let e = Self.flush(fd)
        if e != 0 { throw Failure(code: e) }
    }

    private func syncFolder(_ folder: URL) throws(Failure) {
        if let e = fault(.folderSync) { throw Failure(code: e) }
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure(code: errno) }
        defer { close(fd) }
        let e = Self.flush(fd)
        if e != 0 { throw Failure(code: e) }
    }
}

extension JSONEncoder {
    fileprivate static var journal: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }
}

extension JSONDecoder {
    fileprivate static var journal: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }
}
