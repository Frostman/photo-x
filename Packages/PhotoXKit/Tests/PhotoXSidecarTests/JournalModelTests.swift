import Darwin
import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXSidecar

/// Generated sequences of journal changes, with the file's steps made to
/// fail at random, checked against a small model of what the journal must
/// hold. After every change the file must load as the model; a refused
/// change must leave no trace; and the file cut at any point of an append
/// (the app killed mid-write) must load as the state before or after it.
struct JournalModelTests {
    typealias Share = ReconnectedShareTests

    /// What one photo's record must hold (`updated` aside).
    struct Expected: Equatable, CustomStringConvertible {
        var location: SidecarLocation
        var path: URL
        var photo: PhotoCheck
        var intent: SidecarIntent
        var baseline: SidecarFields
        var description: String { "\(location.sidecarName)@\(path.path) \(intent) over \(baseline)" }
    }

    static func project(_ records: [SidecarLocation: PendingScore]) -> [SidecarLocation: Expected] {
        records.mapValues { Expected(location: $0.location, path: $0.location.folder, photo: $0.photo,
                                     intent: $0.intent, baseline: $0.baseline) }
    }

    /// SplitMix64: the same sequence for a seed on every run.
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static let local = URL(fileURLWithPath: "/private/var/mobile/Containers/Shared/AppGroup/X/File Provider Storage/shoot")
    static let localVolume = VolumeIdentity(kind: .shareSource, value: "local")
    /// Two names on the share (either mount path) and one in a local folder.
    static func location(_ g: inout Generator) -> SidecarLocation {
        switch Int.random(in: 0..<5, using: &g) {
        case 0: SidecarLocation(folder: Share.before, volume: Share.share, sidecarName: "DSC00001.xmp")
        case 1: SidecarLocation(folder: Share.after, volume: Share.share, sidecarName: "DSC00001.xmp")
        case 2: SidecarLocation(folder: Share.before, volume: Share.share, sidecarName: "DSC00002.xmp")
        case 3: SidecarLocation(folder: Share.after, volume: Share.share, sidecarName: "DSC00002.xmp")
        default: SidecarLocation(folder: local, volume: localVolume, sidecarName: "DSC00003.xmp")
        }
    }

    static let photo = PhotoCheck(captureTime: ReconnectedShareTests.shot, imageSize: 50_000_000)
    static let reshot = PhotoCheck(captureTime: ReconnectedShareTests.shot, imageSize: 51_000_000)
    static let ratings: [String?] = [nil, "1", "3", "5", "-1"]
    static let labels: [String?] = [nil, "Red", "Green"]

    static func intent(_ g: inout Generator) -> SidecarIntent {
        var i = SidecarIntent()
        if Bool.random(using: &g) { i.rating = .some(ratings.randomElement(using: &g)!) }
        if Bool.random(using: &g) || i.isEmpty { i.label = .some(labels.randomElement(using: &g)!) }
        return i
    }

    static func fields(_ g: inout Generator) -> SidecarFields {
        SidecarFields(rating: ratings.randomElement(using: &g)!, label: labels.randomElement(using: &g)!)
    }

    enum Op: CustomStringConvertible {
        case record(SidecarIntent, SidecarLocation, PhotoCheck, SidecarFields)
        case confirm(SidecarLocation, SidecarFields)
        case set(SidecarIntent, SidecarLocation, PhotoCheck, SidecarFields)
        case remove(SidecarLocation)
        var description: String {
            switch self {
            case .record(let i, let l, _, _): "record \(i) at \(l.sidecarName)@\(l.folder.lastPathComponent)"
            case .confirm(let l, let f): "confirm \(f) at \(l.sidecarName)@\(l.folder.lastPathComponent)"
            case .set(let i, let l, _, _): "set \(i) at \(l.sidecarName)@\(l.folder.lastPathComponent)"
            case .remove(let l): "remove \(l.sidecarName)@\(l.folder.lastPathComponent)"
            }
        }
    }

    static func op(_ g: inout Generator) -> Op {
        let l = location(&g)
        let p = Int.random(in: 0..<10, using: &g) == 0 ? reshot : photo
        switch Int.random(in: 0..<10, using: &g) {
        case 0..<4: return .record(intent(&g), l, p, fields(&g))
        case 4..<7: return .confirm(l, fields(&g))
        case 7..<9: return .set(Int.random(in: 0..<6, using: &g) == 0 ? SidecarIntent() : intent(&g), l, p, fields(&g))
        default: return .remove(l)
        }
    }

    /// What `op` must leave, or nil if it must be refused.
    static func apply(_ op: Op, to model: [SidecarLocation: Expected]) -> [SidecarLocation: Expected]? {
        var m = model
        switch op {
        case .record(let intent, let l, let photo, let baseline):
            if let e = m[l], e.photo != photo { return nil }
            var e = m[l] ?? Expected(location: l, path: l.folder, photo: photo, intent: SidecarIntent(), baseline: baseline)
            e.intent = e.intent.merged(with: intent)
            m[l] = e
        case .confirm(let l, let onDisk):
            guard var e = m[l] else { break }
            if let r = e.intent.rating, r == onDisk.rating { e.intent.rating = nil }
            if let x = e.intent.label, x == onDisk.label { e.intent.label = nil }
            e.baseline = onDisk
            m[l] = e.intent.isEmpty ? nil : e
        case .set(let intent, let l, let photo, let baseline):
            if intent.isEmpty { m[l] = nil; break }
            let earlier = m[l]
            m[l] = Expected(location: earlier?.location ?? l, path: earlier?.path ?? l.folder, photo: earlier?.photo ?? photo,
                            intent: intent, baseline: earlier?.baseline ?? baseline)
        case .remove(let l):
            m[l] = nil
        }
        return m
    }

    static func run(_ op: Op, on j: PendingScoresJournal) throws(PendingScoresJournal.Failure) {
        switch op {
        case .record(let i, let l, let p, let b): try j.record(i, at: l, photo: p, baseline: b)
        case .confirm(let l, let f): try j.confirm(l, onDisk: f)
        case .set(let i, let l, let p, let b): try j.set(i, at: l, photo: p, baseline: b)
        case .remove(let l): try j.remove(l)
        }
    }

    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "photox-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// The journal `data` loads as (in a folder of its own).
    func load(_ data: Data) throws -> [SidecarLocation: Expected] {
        let folder = dir.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "pending-scores.log")
        try data.write(to: url)
        return Self.project(try PendingScoresJournal(url: url).records)
    }

    /// Steps that may be made to fail; `truncate` only with a write or
    /// flush failure (it's the cut-back after one), and then the rewrite
    /// without the refused line may fail too.
    static let failing: [[PendingScoresJournal.Step]] = [
        [.appendWrite], [.appendFlush], [.folderSync], [.compactWrite], [.compactRename],
        [.appendFlush, .truncate], [.appendWrite, .truncate], [.appendFlush, .truncate, .compactWrite], [.appendFlush, .truncate, .folderSync],
    ]

    /// One generated sequence. `start`: the file it begins from.
    func sequence(seed: UInt64, ops count: Int, start: Data = Data(), cuts: Int = 6) throws {
        var g = Generator(state: seed)
        let url = dir.appending(path: "journal-\(seed).log")
        try start.write(to: url)
        // Armed faults: each fails its step once.
        var armed: Set<PendingScoresJournal.Step> = []
        var beforeAppend: Data?
        let faults: (PendingScoresJournal.Step) -> Int32? = { step in
            if step == .appendWrite { beforeAppend = try? Data(contentsOf: url) }
            guard armed.remove(step) != nil else { return nil }
            return EIO
        }
        if Bool.random(using: &g) { armed = Set(Self.failing.randomElement(using: &g)!) }
        let j = try PendingScoresJournal(url: url, compactAfter: 8, faults: faults)
        armed = []
        var model = Self.project(j.records)
        #expect(try load(Data(contentsOf: url)) == model, "seed \(seed): the loaded file")
        // Set once a refused change couldn't be taken back out of the file:
        // then it alone may come back, and nothing more is saved.
        var stuck: [SidecarLocation: Expected]?
        for step in 0..<count {
            let op = Self.op(&g)
            let opContext = "seed \(seed) step \(step): \(op)"
            armed = Int.random(in: 0..<4, using: &g) == 0 ? Set(Self.failing.randomElement(using: &g)!) : []
            let context = opContext + " failing \(armed.map { "\($0)" }.sorted())"
            beforeAppend = nil
            let before = try Data(contentsOf: url)
            let expected = Self.apply(op, to: model)
            var refused = false
            let wasBroken = j.broken
            do { try Self.run(op, on: j) } catch {
                refused = true
                // Once saving stopped, every refusal says so.
                if wasBroken { #expect(error.stopped || error.code == EEXIST, "\(context): a stopped journal says so") }
            }
            let after = try Data(contentsOf: url)
            if let stuck {
                // Nothing more is saved (a change with nothing to save is fine).
                #expect(refused || expected == model, "\(context): saved after the journal broke")
                // What the queue reads (its one copy of pending changes) never
                // takes a refused change.
                #expect(Self.project(j.records) == model, "\(context): memory after the journal broke")
                let state = try load(after)
                #expect(state == model || state == stuck, "\(context): the file after the journal broke")
            } else if refused {
                // Refused (a fault, or another photo's record): no trace,
                // unless the line and the rewrite both stuck (then only it).
                #expect(Self.project(j.records) == model, "\(context): memory after a refusal")
                let state = try load(after)
                if j.broken {
                    stuck = expected
                    #expect(state == model || state == expected, "\(context): the file after a refusal that stuck")
                } else {
                    #expect(state == model, "\(context): the file after a refusal")
                }
            } else {
                #expect(expected != nil, "\(context): should have been refused")
                if let expected { model = expected }
                #expect(Self.project(j.records) == model, "\(context): memory")
                #expect(try load(after) == model, "\(context): the file")
            }
            // Killed mid-append: every cut of what it appended loads as before or after.
            if let start = beforeAppend, after.count > start.count, after.prefix(start.count) == start {
                let old = try load(before)
                #expect(try load(start) == old, "\(context): compacted before the append")
                var points = Set((0..<cuts).map { _ in Int.random(in: start.count...after.count, using: &g) })
                for (i, byte) in after.enumerated() where i >= start.count && byte == UInt8(ascii: "\n") { points.insert(i + 1) }
                for cut in points.sorted() {
                    let state = try load(after.prefix(cut))
                    #expect(state == old || state == model || state == stuck, "\(context): cut at \(cut) of \(after.count) loads as neither")
                }
            }
            armed = []
        }
        // A fresh load agrees too.
        let end = try load(Data(contentsOf: url))
        #expect(end == model || end == stuck, "seed \(seed): reloaded at the end")
    }

    @Test(arguments: 0..<150) func generatedSequences(seed: Int) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try sequence(seed: UInt64(seed), ops: 40)
    }

    /// An earlier build's journal with the share's sidecar under both mount
    /// paths, as two records (the same photo, a reshoot, or photos that
    /// can't be told apart), folded at load; the rewrite may fail.
    @Test(arguments: 0..<80) func generatedSequencesFromTwinRecords(seed: Int) throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        var g = Generator(state: UInt64(seed) &+ 1_000_000)
        let checks = [Self.photo, Self.reshot, PhotoCheck(captureTime: nil, imageSize: PhotoCheck.unknownSize),
                      PhotoCheck(captureTime: nil, imageSize: 50_000_000), PhotoCheck(captureTime: ReconnectedShareTests.shot, imageSize: 0)]
        var start = Data()
        for (i, folder) in [Share.before, Share.after].enumerated() {
            let url = dir.appending(path: "twin-\(seed)-\(i).log")
            let j = try PendingScoresJournal(url: url)
            for name in ["DSC00001.xmp", "DSC00002.xmp"] where Bool.random(using: &g) || i == 0 {
                try j.record(Self.intent(&g), at: SidecarLocation(folder: folder, volume: Share.share, sidecarName: name),
                             photo: checks.randomElement(using: &g)!, baseline: Self.fields(&g),
                             now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)))
            }
            if FileManager.default.fileExists(atPath: url.path) { start += try Data(contentsOf: url) }
        }
        try sequence(seed: UInt64(seed) &+ 2_000_000, ops: 30, start: start)
    }

    /// A compaction whose folder flush failed: the append it ran for
    /// flushes the folder again before its line goes in, and is refused if
    /// it can't; then the next append owes it.
    @Test func aCompactionsFolderFlushIsOwedByTheNextAppend() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "owed.log")
        var steps: [PendingScoresJournal.Step] = []
        var failSync = 0
        let j = try PendingScoresJournal(url: url, compactAfter: 4, faults: { step in
            steps.append(step)
            if step == .folderSync, failSync > 0 { failSync -= 1; return EIO }
            return nil
        })
        let l = SidecarLocation(folder: Self.local, volume: Self.localVolume, sidecarName: "DSC00003.xmp")
        for r in ["1", "2", "3", "4"] { try j.record(SidecarIntent(rating: .some(r)), at: l, photo: Self.photo, baseline: .empty) }
        // The fifth compacts first; both folder flushes fail: refused.
        steps = []
        failSync = 2
        #expect(throws: PendingScoresJournal.Failure.self) {
            try j.record(SidecarIntent(label: .some("Red")), at: l, photo: Self.photo, baseline: .empty)
        }
        #expect(steps == [.compactWrite, .compactRename, .folderSync, .folderSync])
        #expect(j.records[l]?.intent == SidecarIntent(rating: .some("4")))
        // Still owed: flushed before the next line is written.
        steps = []
        try j.record(SidecarIntent(label: .some("Red")), at: l, photo: Self.photo, baseline: .empty)
        #expect(steps == [.folderSync, .appendWrite, .appendFlush])
        // Paid.
        steps = []
        try j.record(SidecarIntent(label: .some("Green")), at: l, photo: Self.photo, baseline: .empty)
        #expect(steps == [.appendWrite, .appendFlush])
        #expect(Self.project(try PendingScoresJournal(url: url).records) == Self.project(j.records))
    }

    /// The journal is never in a backup: a new file, one an earlier build
    /// left unmarked, and each compaction's replacement are all marked.
    @Test func theJournalIsLeftOutOfBackups() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        func excluded(_ url: URL) throws -> Bool {
            try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
        }
        let url = dir.appending(path: "backup.log")
        let l = SidecarLocation(folder: Self.local, volume: Self.localVolume, sidecarName: "DSC00003.xmp")
        let j = try PendingScoresJournal(url: url, compactAfter: 2)
        try j.record(SidecarIntent(rating: .some("1")), at: l, photo: Self.photo, baseline: .empty)
        #expect(try excluded(url), "a new file")
        for r in ["2", "3", "4"] { try j.record(SidecarIntent(rating: .some(r)), at: l, photo: Self.photo, baseline: .empty) }
        #expect(try excluded(url), "after compactions")
        // An earlier build's file, unmarked: marked when it's opened.
        let old = dir.appending(path: "old.log")
        try Data(contentsOf: url).write(to: old)
        #expect(try !excluded(old))
        _ = try PendingScoresJournal(url: old)
        #expect(try excluded(old))
    }

    /// Lines this build can't read stay byte for byte, invalid UTF-8 too.
    @Test func unreadableLinesSurviveACompactionByteForByte() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "foreign.log")
        let foreign = Data([0x76, 0x39, 0x20, 0xFF, 0xFE, 0x80, 0x41]) + Data("\n".utf8)
        try foreign.write(to: url)
        let j = try PendingScoresJournal(url: url, compactAfter: 2)
        let l = SidecarLocation(folder: Self.local, volume: Self.localVolume, sidecarName: "DSC00003.xmp")
        for r in ["1", "2", "3", "4"] { try j.record(SidecarIntent(rating: .some(r)), at: l, photo: Self.photo, baseline: .empty) }
        let data = try Data(contentsOf: url)
        #expect(data.prefix(foreign.count) == foreign)
        #expect(Self.project(try PendingScoresJournal(url: url).records) == Self.project(j.records))
    }
}
