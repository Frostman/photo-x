import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXSidecar

/// Generated sessions of the write queue over a card and a journal file:
/// taps, failing writes, failing journal appends, the card pulled and put back, another app editing
/// a sidecar, the user's choices for conflicts, reopening the folder and
/// relaunching the app. Checked against what the user chose:
/// - after every settle, what the queue holds as unconfirmed is exactly
///   what the journal file holds (one truth, whatever failed), less the
///   confirms of verified writes the journal still owes;
/// - nothing is ever written that the user didn't choose (or another app
///   didn't write): every value on disk is one of those;
/// - at the end, with the card back and every conflict settled for the
///   user's change, each photo holds the user's last choice per field (or
///   what was on disk when they chose to keep it), and the journal is empty.
struct QueueModelTests {
    typealias Model = JournalModelTests
    static let folder = SidecarWriterTests.folder
    static let names = ["DSC00001", "DSC00002", "DSC00003"]
    static let away = VolumeIdentity(kind: .volumeUUID, value: "ANOTHER-CARD")

    static func location(_ stem: String) -> SidecarLocation {
        SidecarLocation(folder: folder, volume: MemoryFileSystem.defaultVolume, sidecarName: stem + ".xmp")
    }

    static func check(_ stem: String) -> PhotoCheck {
        let i = Int64(names.firstIndex(of: stem)!)
        return PhotoCheck(captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 10, minute: 0, second: Int(i),
                                                   subsecondDigits: "10"), imageSize: 100 + i)
    }

    /// The card: three photos, the first two with a 4★ Green sidecar.
    static func card() -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        for (i, stem) in names.enumerated() {
            fs.add(folder.appending(path: stem + ".ARW").path, data: Data(repeating: UInt8(i + 1), count: 100 + i))
            if i < 2 { fs.add(folder.appending(path: stem + ".xmp").path, data: Data(SidecarCorpus.mac.utf8)) }
        }
        return fs
    }

    static func onDisk(_ fs: MemoryFileSystem, _ stem: String) -> SidecarFields? {
        guard let data = fs.contents(folder.appending(path: stem + ".xmp").path) else { return .empty }
        return try? SidecarEditor.read(data)
    }

    /// What the folder shows when it's opened: each photo, its sidecar.
    static func current(_ fs: MemoryFileSystem) -> [String: (photo: PhotoCheck, onDisk: SidecarFields?)] {
        Dictionary(uniqueKeysWithValues: names.map { ($0 + ".xmp", (check($0), onDisk(fs, $0))) })
    }

    /// The journal's storage: the steps armed fail once each, the next time
    /// they run; how many failed.
    final class JournalFaults: Sendable {
        let state = Mutex((armed: Set<PendingScoresJournal.Step>(), refusing: 0))
        /// Replaces whatever is still armed, so failures never pile up into
        /// a journal that stops saving (`broken`: its own tests).
        func arm(_ steps: Set<PendingScoresJournal.Step>) { state.withLock { $0.armed = steps } }
        /// Failures that may refuse a change: not a compaction's write or
        /// rename (a failed compaction leaves the file as it was, and the
        /// change is appended anyway).
        var refusing: Int { state.withLock { $0.refusing } }
        /// Ways a step of saving can fail, alone or together, short of
        /// stopping the journal: an append's write or flush, its cut-back
        /// (then the file is rewritten), a compaction's write, rename or
        /// folder flush, a new file's folder flush.
        static let ways: [Set<PendingScoresJournal.Step>] = [
            [.appendWrite], [.appendFlush], [.appendWrite, .truncate], [.appendFlush, .truncate],
            [.appendFlush, .truncate, .folderSync], [.compactWrite], [.compactRename], [.folderSync],
        ]
        func journal(_ url: URL) throws -> PendingScoresJournal {
            // Compacted often, so its steps fail too.
            try PendingScoresJournal(url: url, compactAfter: 6, faults: { [self] step in
                state.withLock { s in
                    guard s.armed.remove(step) != nil else { return nil }
                    if step != .compactWrite && step != .compactRename { s.refusing += 1 }
                    return EIO
                }
            })
        }
    }

    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "photox-queue-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// A field value the user (or another app) may set.
    static let ratings: [String?] = [nil, "1", "2", "3", "5", "-1"]
    static let labels: [String?] = [nil, "Red", "Yellow"]

    func session(seed: UInt64, steps: Int) async throws {
        var g = Model.Generator(state: seed)
        let fs = Self.card()
        let url = dir.appending(path: "journal-\(seed).log")
        let faults = JournalFaults()
        var q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try faults.journal(url), retryDelays: [])
        await q.replayJournal(in: Self.folder, on: MemoryFileSystem.defaultVolume, current: Self.current(fs))
        // What each photo must end with: per field, nil for "whatever it holds".
        var want: [String: SidecarFields] = [:]
        // Every value each field ever had a reason to hold.
        var allowed: [String: (ratings: Set<String?>, labels: Set<String?>)] = [:]
        // What the folder showed when it was last opened.
        var shown: [String: SidecarFields] = [:]
        for stem in Self.names {
            let f = Self.onDisk(fs, stem) ?? .empty
            want[stem] = f
            allowed[stem] = ([f.rating], [f.label])
            shown[stem] = f
        }
        // The user's choices not yet on disk, as the model knows them (never
        // read from the queue): each must be either still queued with that
        // value, or on disk (`reconcile`).
        var mine: [String: SidecarIntent] = [:]
        /// After `idle()`: checks `mine` against the queue and the disk, and
        /// drops what's settled. A tap the queue dropped fails here.
        func reconcile(_ stem: String, _ context: String) async {
            guard let chosen = mine[stem], !chosen.isEmpty else { return }
            let queued = await q.unconfirmed[Self.location(stem)] ?? SidecarIntent()
            let disk = Self.onDisk(fs, stem) ?? .empty
            var still = SidecarIntent()
            if let r = chosen.rating {
                if queued.rating == .some(r) { still.rating = r } else {
                    #expect(disk.rating == r, "\(context): \(stem) rating \(String(describing: r)) neither queued (\(queued)) nor on disk (\(disk))")
                }
            }
            if let l = chosen.label {
                if queued.label == .some(l) { still.label = l } else {
                    #expect(disk.label == l, "\(context): \(stem) label \(String(describing: l)) neither queued (\(queued)) nor on disk (\(disk))")
                }
            }
            mine[stem] = still
        }
        func settle(_ context: String) async throws {
            await q.idle()
            for stem in Self.names { await reconcile(stem, context) }
            // One truth: the journal file holds exactly what the queue does
            // (less what a verified write settled that it couldn't take yet).
            let owed = await q.owedConfirms
            let journal = try PendingScoresJournal(url: url).records.compactMapValues { r -> PendingScore? in
                var less = r
                for onDisk in owed[r.location] ?? [] { less.intent = less.intent.notYet(on: onDisk) }
                return less.intent.isEmpty ? nil : less
            }
            let held = await q.unconfirmed
            #expect(Set(journal.keys) == Set(held.keys), "\(context): journal \(journal.keys.map(\.sidecarName)) vs queue \(held.keys.map(\.sidecarName))")
            for (location, intent) in held {
                #expect(journal[location]?.intent == intent, "\(context): \(location.sidecarName) journal \(String(describing: journal[location]?.intent)) vs queue \(intent)")
            }
            // Nothing written that no one chose.
            for stem in Self.names {
                guard let f = Self.onDisk(fs, stem), let a = allowed[stem] else { continue }
                #expect(a.ratings.contains(f.rating), "\(context): \(stem) rating \(String(describing: f.rating)) never chosen")
                #expect(a.labels.contains(f.label), "\(context): \(stem) label \(String(describing: f.label)) never chosen")
            }
        }
        /// The user keeps what's on disk (or drops their change).
        func keep(_ stem: String) {
            let f = Self.onDisk(fs, stem) ?? .empty
            want[stem] = f
            mine[stem] = nil
        }
        for step in 0..<steps {
            let context = "seed \(seed) step \(step)"
            let stem = Self.names.randomElement(using: &g)!
            let location = Self.location(stem)
            switch Int.random(in: 0..<100, using: &g) {
            case 0..<40:
                // A tap.
                var intent = SidecarIntent()
                if Bool.random(using: &g) { intent.rating = .some(Self.ratings.randomElement(using: &g)!) }
                if Bool.random(using: &g) || intent.isEmpty { intent.label = .some(Self.labels.randomElement(using: &g)!) }
                let refusing = faults.refusing
                do {
                    try await q.enqueue(intent, at: location, shownOnDisk: shown[stem]!, photo: Self.check(stem))
                    mine[stem] = (mine[stem] ?? SidecarIntent()).merged(with: intent)
                    if let r = intent.rating { want[stem]!.rating = r; allowed[stem]!.ratings.insert(r) }
                    if let l = intent.label { want[stem]!.label = l; allowed[stem]!.labels.insert(l) }
                } catch {
                    // Refused only when the journal couldn't take it (the
                    // tap isn't applied; the app says so).
                    #expect(faults.refusing > refusing, "\(context): a tap was refused: \(error)")
                }
            case 40..<46:
                // Saving to the journal fails next (a tap, a confirm, a
                // discard, a compaction).
                faults.arm(JournalFaults.ways.randomElement(using: &g)!)
            case 46..<52:
                // The next write step fails somewhere.
                let op: FileSystemError.Operation = [.create, .write, .sync, .rename, .remove].randomElement(using: &g)!
                fs.failNext(op, code: [EIO, ETIMEDOUT, ENOSPC].randomElement(using: &g)!)
            case 52..<60:
                try await settle(context)
            case 60..<64:
                // An interrupted write's temp file (an earlier session's):
                // the next write of the photo finds it, and the user
                // chooses (Apply adds its values to the allowed ones).
                await q.idle()
                let tempPath = Self.folder.appending(path: "." + stem + ".xmp.photox-next").path
                guard fs.contents(tempPath) == nil else { break }
                let r = ["1", "2", "3"].randomElement(using: &g)!
                fs.add(tempPath, data: Data(SidecarCorpus.mac.replacingOccurrences(of: "<xmp:Rating>4</xmp:Rating>",
                                                                                 with: "<xmp:Rating>\(r)</xmp:Rating>").utf8))
            case 64..<68:
                // Another app changes the photo's sidecar, settled or not
                // (its unsaved change still wins where it sets a field,
                // once the user chooses theirs).
                await q.idle()
                await reconcile(stem, context)
                let unsaved = mine[stem] ?? SidecarIntent()
                var text = SidecarCorpus.mac
                let r = ["1", "2", "3"].randomElement(using: &g)!
                text = text.replacingOccurrences(of: "<xmp:Rating>4</xmp:Rating>", with: "<xmp:Rating>\(r)</xmp:Rating>")
                fs.add(Self.folder.appending(path: stem + ".xmp").path, data: Data(text.utf8))
                let f = Self.onDisk(fs, stem)!
                want[stem] = unsaved.applied(to: f)
                allowed[stem]!.ratings.insert(f.rating)
                allowed[stem]!.labels.insert(f.label)
            case 68..<76:
                // The user's choice for a photo that needs one.
                await q.idle()
                guard let status = await q.statuses[location] else { break }
                switch status {
                case .changedElsewhere(let onDisk, _):
                    switch Int.random(in: 0..<3, using: &g) {
                    case 0:
                        if await q.resolve(location, .keepDisk(onDisk: onDisk)) { keep(stem) }
                    case 1:
                        _ = await q.resolve(location, .writeMine(onDisk: onDisk))
                    default:
                        if await q.resolve(location, .discardChange) { keep(stem) }
                    }
                case .leftover(let temp, _):
                    if Bool.random(using: &g) {
                        _ = await q.resolve(location, .discardLeftover)
                        break
                    }
                    // Apply: the interrupted write's values, where nothing
                    // newer is unsaved, once its temp file is gone.
                    await reconcile(stem, context)
                    let unsaved = mine[stem] ?? SidecarIntent()
                    guard await q.resolve(location, .applyLeftover) else { break }
                    await q.idle()
                    let tempPath = Self.folder.appending(path: "." + stem + ".xmp.photox-next").path
                    if let intended = temp.intended, fs.contents(tempPath) == nil {
                        // The Apply stands: its values are the user's choice.
                        var applied = SidecarIntent()
                        if unsaved.rating == nil { applied.rating = .some(intended.rating) }
                        if unsaved.label == nil { applied.label = .some(intended.label) }
                        if let r = applied.rating { want[stem]!.rating = r; allowed[stem]!.ratings.insert(r) }
                        if let l = applied.label { want[stem]!.label = l; allowed[stem]!.labels.insert(l) }
                        mine[stem] = unsaved.merged(with: applied)
                    }
                case .failed:
                    if Bool.random(using: &g) { await q.retryWaiting() } else if await q.resolve(location, .discardChange) { keep(stem) }
                default:
                    break
                }
            case 76..<82:
                fs.setVolume(Self.away, for: Self.folder.path)
            case 82..<88:
                fs.setVolume(MemoryFileSystem.defaultVolume, for: Self.folder.path)
                await q.retryWaiting()
            case 88..<94:
                // The folder opened again in this session.
                await q.idle()
                await q.forgetSettled(in: Self.folder, on: MemoryFileSystem.defaultVolume)
                let now = Self.current(fs)
                for stem in Self.names { shown[stem] = now[stem + ".xmp"]?.onDisk ?? shown[stem] }
                let left = await q.replayJournal(in: Self.folder, on: MemoryFileSystem.defaultVolume, current: now)
                #expect(left.differentPhoto.isEmpty && left.unidentified.isEmpty, "\(context): \(left)")
            default:
                // A relaunch: a new queue over the journal file.
                await q.idle()
                try await settle(context + " before a relaunch")
                q = SidecarWriteQueue(fs: fs, host: RecordingHost(), journal: try faults.journal(url), retryDelays: [])
                let now = Self.current(fs)
                for stem in Self.names { shown[stem] = now[stem + ".xmp"]?.onDisk ?? shown[stem] }
                let left = await q.replayJournal(in: Self.folder, on: MemoryFileSystem.defaultVolume, current: now)
                #expect(left.differentPhoto.isEmpty && left.unidentified.isEmpty, "\(context): \(left)")
            }
        }
        // The card back, every failure tried again, every conflict settled
        // for the user's change, every leftover discarded.
        fs.setVolume(MemoryFileSystem.defaultVolume, for: Self.folder.path)
        for round in 0..<12 {
            await q.retryWaiting()
            await q.idle()
            let statuses = await q.statuses
            if statuses.isEmpty { break }
            for (location, status) in statuses {
                switch status {
                case .changedElsewhere(let onDisk, _): _ = await q.resolve(location, .writeMine(onDisk: onDisk))
                case .leftover: _ = await q.resolve(location, .discardLeftover)
                default: break
                }
            }
            await q.idle()
            #expect(round < 11, "seed \(seed): never settled: \(statuses)")
        }
        try await settle("seed \(seed) at the end")
        let left = await q.unconfirmed
        #expect(left.isEmpty, "seed \(seed): \(left)")
        // The journal is empty but for confirms it still owes: the last for
        // each photo is what its sidecar holds, and paid in order they
        // settle its record.
        let owed = await q.owedConfirms
        for (location, record) in try PendingScoresJournal(url: url).records {
            let onDisk = Self.onDisk(fs, String(location.sidecarName.dropLast(4)))
            var less = record.intent
            for f in owed[location] ?? [] { less = less.notYet(on: f) }
            #expect(owed[location]?.last != nil && owed[location]?.last == onDisk && less.isEmpty,
                    "seed \(seed): the journal at the end holds \(location.sidecarName): \(record)")
        }
        for stem in Self.names {
            #expect(Self.onDisk(fs, stem) == want[stem], "seed \(seed): \(stem) holds \(String(describing: Self.onDisk(fs, stem))), the user chose \(String(describing: want[stem]))")
        }
    }

    @Test(arguments: 0..<120) func generatedSessions(seed: Int) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try await session(seed: UInt64(seed), steps: 60)
    }
}
