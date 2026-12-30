import Foundation
import PhotoXFiles
import PhotoXModel

/// One photo for the Photos library: its HIF/JPG and what goes along.
public struct PhotosItem: Sendable, Equatable {
    public var file: PhotoFile
    public var captureTime: CaptureTime?
    /// 1–5, or 0 (unrated or rejected: Photos has no reject).
    public var stars: Int
    /// `photox-<colour>` for its label (Photos has no colour labels).
    public var keywords: [String]

    public init(file: PhotoFile, captureTime: CaptureTime?, score: Score) {
        self.file = file
        self.captureTime = captureTime
        stars = score.isRejected ? 0 : score.rating.stars
        keywords = score.label.map { ["photox-\($0.rawValue)"] } ?? []
    }

    /// What identifies this photo across exports: name, size and capture
    /// time to the sub-second. Another photo that shares the name (the
    /// camera's numbering restarts, two bodies) has another size or time.
    /// Without a capture time ("-") name and size decide (`PhotosRecord.state`).
    public var key: String {
        let time = captureTime.map {
            String(format: "%04d-%02d-%02dT%02d:%02d:%02d", $0.year, $0.month, $0.day, $0.hour, $0.minute, $0.second)
                + ($0.subsecondDigits.map { "." + $0 } ?? "") + ($0.utcOffsetMinutes.map { "@\($0)" } ?? "")
        } ?? "-"
        return "\(file.name.lowercased())|\(file.fingerprint.size)|\(time)"
    }

    /// The capture time as a moment, with its own UTC offset, else in
    /// `zone` (the camera's clock is usually set to local time).
    public func captureDate(in zone: TimeZone = .current) -> Date? {
        guard let t = captureTime else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = t.utcOffsetMinutes.flatMap { TimeZone(secondsFromGMT: $0 * 60) } ?? zone
        let components = DateComponents(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute, second: t.second)
        return calendar.date(from: components).map { $0.addingTimeInterval(t.fraction) }
    }
}

/// What an export to Photos sends: each photo's HIF/JPG (photos without
/// one are left out), less those PhotoX sent before.
public struct PhotosPlan: Sendable, Equatable {
    public var items: [PhotosItem]
    /// Stems of photos without a HIF/JPG.
    public var withoutImage: [String]
    /// Video clips among them: not added.
    public var clips = 0

    /// `shown`: what the photos are called on screen.
    public init(_ photos: [(photo: Photo, captureTime: CaptureTime?, score: Score)], shown: ShootNames = .plain) {
        var items: [PhotosItem] = [], without: [String] = []
        for p in photos {
            if p.photo.clip != nil {
                clips += 1
                continue
            }
            guard let file = p.photo.compressed else {
                without.append(shown.name(p.photo))
                continue
            }
            items.append(PhotosItem(file: file, captureTime: p.captureTime, score: p.score))
        }
        self.items = items
        withoutImage = without
    }

    public var bytes: Int64 { items.reduce(0) { $0 + $1.file.fingerprint.size } }
}

/// Every photo PhotoX added to the Photos library, by `PhotosItem.key`:
/// an append-only log in the app's own storage. Before a photo is handed
/// to Photos a "sending" line goes in (`key<TAB>~`), after it the asset's
/// identifier (`key<TAB>identifier`). A photo left at "sending" (PhotoX was
/// stopped in between) may or may not be in Photos: it's skipped like the
/// sent ones, and listed apart. When Photos refuses a photo (nothing was
/// added), `-<TAB>key` takes that "sending" line back (key second: a build
/// from before refusals reads it as a photo named "-", and the photo stays
/// "maybe"). A line cut short by a crash is ignored.
public final class PhotosRecord: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case sent
        /// Handed to Photos, but PhotoX never heard back.
        case maybe
    }

    private let url: URL
    private let lock = NSLock()
    private var entries: [String: State] = [:]
    /// Keys by their file (`name|size|`), for photos looked up without a time.
    private var byFile: [String: Set<String>] = [:]
    /// Why the record couldn't be read: then export to Photos is off (it
    /// could add photos twice).
    public let problem: String?

    public init(url: URL) {
        self.url = url
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            problem = nil
            return
        } catch {
            problem = "PhotoX couldn’t read its note of what went to Photos (\(error.localizedDescription)), so exporting to Photos could add photos twice."
            return
        }
        problem = nil
        // Lenient: a name cut mid-character by a crash can't hide the rest.
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, !parts[1].isEmpty else { continue }
            let key = String(parts[0])
            if key == "-" {
                let refused = String(parts[1])
                if entries[refused] == .maybe { set(refused, nil) }
            } else if parts[1] == "~" {
                if entries[key] == nil { set(key, .maybe) }
            } else if parts[1] == "-" {
                // The earlier form of a refusal (no identifier is "-").
                if entries[key] == .maybe { set(key, nil) }
            } else {
                set(key, .sent)
            }
        }
    }

    /// The photo's state. One noted with its capture time and without it
    /// (its header couldn't be read one of those times) is the same
    /// photo: then name and size decide. Sent wins over maybe.
    public func state(_ key: String) -> State? {
        lock.withLock {
            guard let bar = key.lastIndex(of: "|") else { return entries[key] }
            let file = String(key[...bar])
            let found: [State?] = key[key.index(after: bar)...] == "-"
                ? (byFile[file] ?? []).map { entries[$0] }
                : [entries[key], entries[file + "-"]]
            if found.contains(.sent) { return .sent }
            return found.contains(.maybe) ? .maybe : nil
        }
    }

    public func contains(_ key: String) -> Bool { state(key) != nil }

    /// Notes that a photo is about to go to Photos, on disk first. True
    /// when that made it "maybe" (it wasn't noted before).
    @discardableResult
    public func sending(_ key: String) throws -> Bool {
        try lock.withLock {
            let new = entries[key] == nil
            if new { set(key, .maybe) }
            do {
                try append(key, "~")
            } catch {
                if new { set(key, nil) }
                throw error
            }
            return new
        }
    }

    /// Photos refused a photo that `sending` made "maybe" (nothing was
    /// added): it's not sent after all, on disk first.
    public func refused(_ key: String) throws {
        try lock.withLock {
            guard entries[key] == .maybe else { return }
            try append("-", key)
            set(key, nil)
        }
    }

    /// Notes an added photo. Remembered for this session even if writing
    /// it down fails (the caller says so).
    public func add(_ key: String, identifier: String) throws {
        try lock.withLock {
            set(key, .sent)
            try append(key, identifier)
        }
    }

    /// Sets a key's state, keeping `byFile` in step (under the lock, or in init).
    private func set(_ key: String, _ state: State?) {
        entries[key] = state
        guard let bar = key.lastIndex(of: "|") else { return }
        let file = String(key[...bar])
        if state != nil {
            byFile[file, default: []].insert(key)
        } else {
            byFile[file]?.remove(key)
            if byFile[file]?.isEmpty == true { byFile[file] = nil }
        }
    }

    private func append(_ key: String, _ value: String) throws {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var line = clean(key) + "\t" + clean(value) + "\n"
        if end > 0 {
            // A line cut short by a crash: end it, so it can't swallow this one.
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { line = "\n" + line }
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: Data(line.utf8))
        try handle.synchronize()
    }
}

/// The Photos library as export sees it: add one photo, from its bytes.
/// The app's PhotoKit version and tests' fake implement it.
public protocol PhotosLibrary: Sendable {
    /// Adds a photo with `data` (the file's bytes) under its own name, with
    /// its stars and keywords (when `withScore`), into `album` (a
    /// collection's identifier) or the library only. Returns the new
    /// asset's identifier.
    func add(_ data: Data, name: String, stars: Int, keywords: [String], withScore: Bool, album: String?) async throws -> String

    /// Whether `error` means Photos refused the stars or keywords (then
    /// the photo goes again without them).
    func refusedScore(_ error: any Error) -> Bool

    /// Whether `error` (from `add`) means nothing was added: then the photo
    /// isn't noted as maybe in Photos. Any other error leaves it "maybe".
    func addedNothing(_ error: any Error) -> Bool
}

public enum PhotosExporter {
    public struct Progress: Sendable, Equatable {
        public var done = 0
        public var total = 0
        public var current: String?

        public init(done: Int = 0, total: Int = 0, current: String? = nil) {
            self.done = done
            self.total = total
            self.current = current
        }
    }

    public struct Outcome: Sendable, Equatable {
        public var added = 0
        /// Sent before (PhotoX's record), or already in the album.
        public var alreadyThere = 0
        /// Photos refused stars and keywords: added without them.
        public var scoreRefused = false
        public var stopped = false
        public var failure: String?

        public init() {}
    }

    /// Adds `items` one at a time (read whole, handed to Photos as data),
    /// skipping those in `skip` (keys) and those `record` has (unless
    /// `addAgain`: the user says they're gone from Photos), noting each
    /// added one in `record`. `shouldStop` is asked before each photo and
    /// while Photos takes one; Photos gets `answerWithin` per photo. Either
    /// way the photo handed over stays "maybe" in `record` (Photos may still
    /// add it). The first error ends it, keeping what's done. Originals are
    /// only read.
    public static func run(_ items: [PhotosItem], from source: URL, album: String?, skip: Set<String> = [],
                           addAgain: Bool = false,
                           record: PhotosRecord, library: any PhotosLibrary, read: any FileSystem,
                           answerWithin: Duration = .seconds(60),
                           progress: @Sendable (Progress) -> Void = { _ in },
                           shouldStop: @escaping @Sendable () -> Bool = { false }) async -> Outcome {
        var outcome = Outcome()
        var queue: [PhotosItem] = []
        for item in items {
            if skip.contains(item.key) || (!addAgain && record.contains(item.key)) { outcome.alreadyThere += 1 } else { queue.append(item) }
        }
        var state = Progress(total: queue.count)
        progress(state)
        var withScore = true
        for item in queue {
            if shouldStop() {
                outcome.stopped = true
                break
            }
            state.current = item.file.name
            progress(state)
            do {
                let url = item.file.url(in: source)
                let length = Int(item.file.fingerprint.size) + 1
                let data = try await BlockingIO.run { Result { () throws(FileSystemError) -> Data in
                    try read.read(url, offset: 0, length: length)
                } }.get()
                guard data.count == item.file.fingerprint.size else {
                    throw Exporter.ExportError(description: "\(item.file.name) changed since the folder was opened. Open the folder again to export it.")
                }
                let wantsScore = withScore && (item.stars > 0 || !item.keywords.isEmpty)
                let marked: Bool
                do {
                    marked = try record.sending(item.key)
                } catch {
                    outcome.failure = "Couldn’t note on this device what goes to Photos (\(error.localizedDescription)), so nothing more was added."
                    break
                }
                let name = item.file.name, stars = item.stars, keywords = item.keywords
                func add(withScore: Bool) async throws -> String? {
                    let answer = await waitFor(within: answerWithin, shouldStop: shouldStop) {
                        try await library.add(data, name: name, stars: withScore ? stars : 0, keywords: withScore ? keywords : [],
                                              withScore: withScore, album: album)
                    }
                    switch answer {
                    case .answer(let result): return try result.get()
                    case .stopped:
                        outcome.stopped = true
                        return nil
                    case .timedOut:
                        outcome.failure = "Photos didn’t answer while adding \(name), so nothing more was added. Photos may still add it: look there before exporting it again."
                        return nil
                    }
                }
                var id: String?
                do {
                    do {
                        id = try await add(withScore: wantsScore)
                    } catch let refused where wantsScore && library.refusedScore(refused) {
                        id = try await add(withScore: false)
                        if id != nil {
                            // Only once it went in without them: Photos won't take scores.
                            withScore = false
                            outcome.scoreRefused = true
                        }
                    }
                } catch {
                    // Photos refused it: not maybe there, so the next export
                    // adds it (unless it was noted before this run).
                    if marked, library.addedNothing(error) { try? record.refused(item.key) }
                    throw error
                }
                guard let id else { break }
                outcome.added += 1
                do {
                    try record.add(item.key, identifier: id)
                } catch {
                    outcome.failure = "Added \(item.file.name), but couldn’t note it on this device (\(error)), so exporting again would add it twice."
                    break
                }
            } catch let error as Exporter.ExportError {
                outcome.failure = error.description
                break
            } catch let error as FileSystemError {
                outcome.failure = "Couldn’t read \(item.file.name): \(String(cString: strerror(error.code)))."
                break
            } catch {
                outcome.failure = "Photos couldn’t add \(item.file.name): \(error.localizedDescription)"
                break
            }
            state.done += 1
            progress(state)
        }
        state.current = nil
        progress(state)
        return outcome
    }

    enum Waited<T: Sendable>: Sendable {
        case answer(Result<T, any Error>)
        case stopped
        case timedOut
    }

    /// `work`'s answer, or `.stopped` / `.timedOut` as soon as `shouldStop`
    /// says so or `limit` passes. PhotoKit can't be cancelled: on stop or
    /// time-out `work` goes on by itself and its answer is dropped.
    static func waitFor<T: Sendable>(within limit: Duration, shouldStop: @escaping @Sendable () -> Bool,
                                     _ work: @escaping @Sendable () async throws -> T) async -> Waited<T> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Waited<T>, Never>) in
            let once = Once()
            @Sendable func finish(_ waited: Waited<T>) {
                if once.first() { continuation.resume(returning: waited) }
            }
            Task {
                do { finish(.answer(.success(try await work()))) } catch { finish(.answer(.failure(error))) }
            }
            Task {
                let start = ContinuousClock.now
                while !once.done {
                    try? await Task.sleep(for: .milliseconds(100))
                    if shouldStop() { return finish(.stopped) }
                    if ContinuousClock.now - start >= limit { return finish(.timedOut) }
                }
            }
        }
    }

    /// True for the first caller only.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        var done: Bool { lock.withLock { taken } }
        func first() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
    }
}
