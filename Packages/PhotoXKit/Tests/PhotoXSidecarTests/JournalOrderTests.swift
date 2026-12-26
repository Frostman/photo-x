import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXSidecar

/// The journal file's order: a line this build can't read (damaged, or a
/// newer build's) may have changed or removed the records before it, so
/// those aren't certain; compaction keeps every line in its place; a torn
/// last line is cut off when the journal opens.
struct JournalOrderTests {
    typealias J = JournalReplayTests
    static let p = SidecarWriterTests.location()
    static let q = SidecarWriterTests.location("DSC00002.xmp")
    static let green4 = SidecarFields(rating: "4", label: "Green")
    /// A line no build of this one reads (a newer format).
    static let unreadable = Data("v2 0123456789abcdef {\"removed\":{}}\n".utf8)

    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "photox-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// The lines one change at `location` writes.
    func line(_ intent: SidecarIntent, at location: SidecarLocation) throws -> Data {
        let url = dir.appending(path: "line-\(UUID().uuidString).log")
        try PendingScoresJournal(url: url).record(intent, at: location, photo: J.photo, baseline: Self.green4)
        return try Data(contentsOf: url)
    }

    @Test func aRecordFollowedByAnUnreadableLineIsLeftForTheUser() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        try (try line(W.five, at: Self.p) + Self.unreadable + line(W.five, at: Self.q)).write(to: url)
        let j = try PendingScoresJournal(url: url)
        let before = try #require(j.records[Self.p])
        #expect(before.replay(photo: J.photo, onDisk: Self.green4) == .unidentified, "the line after it may have removed it")
        #expect(j.records[Self.q]?.replay(photo: J.photo, onDisk: Self.green4) == .write, "after it: certain")
        #expect(throws: PendingScoresJournal.Failure.self, "a tap can't take it on") {
            try j.record(.label(.red), at: Self.p, photo: J.photo, baseline: Self.green4)
        }
    }

    /// One sidecar under two mount paths (a reconnected share), with an
    /// unreadable line between them (it may be the older path's removal, a
    /// discard): the fold isn't certain either, wherever its newer part is.
    @Test func aFoldAcrossAnUnreadableLineIsLeftForTheUser() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        let before = Share.location(Share.before), after = Share.location(Share.after)
        try (try line(W.five, at: before) + Self.unreadable + line(.label(.red), at: after)).write(to: url)
        let j = try PendingScoresJournal(url: url)
        #expect(j.records.count == 1)
        let folded = try #require(j.records[after])
        #expect(folded.location.folder == Share.after)
        #expect(folded.replay(photo: J.photo, onDisk: Self.green4) == .unidentified, "the 5★ may have been discarded")
        #expect(try PendingScoresJournal(url: url).records[after]?.replay(photo: J.photo, onDisk: Self.green4) == .unidentified,
                "and after the rewrite")
    }

    /// Three mount paths folded, the rewrite at open failing: the next
    /// append saves the fold and cancels the older paths, newest first, so
    /// a crash anywhere in that write loads as the same record (the oldest
    /// baseline, at the newest path).
    @Test func aThreePathFoldLoadsTheSameWhereverItsSaveIsCut() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        let third = URL(fileURLWithPath: "\(Share.base)/G7H8I9/photos/2026/shoot")
        let paths = [Share.before, Share.after, third].map(Share.location)
        let baselines = [Self.green4, SidecarFields(rating: "3"), SidecarFields(rating: "2", label: "Red")]
        var start = Data()
        for (i, (path, baseline)) in zip(paths, baselines).enumerated() {
            let one = dir.appending(path: "path-\(i).log")
            try PendingScoresJournal(url: one).record(i == 1 ? .label(.yellow) : W.five, at: path, photo: J.photo, baseline: baseline)
            start += try Data(contentsOf: one)
        }
        try start.write(to: url)
        var failCompaction = true
        let j = try PendingScoresJournal(url: url, faults: { step in
            guard step == .compactWrite, failCompaction else { return nil }
            failCompaction = false
            return EIO
        })
        let expected = try #require(j.records[paths[2]])
        #expect(expected.location.folder == third)
        #expect(expected.baseline == Self.green4, "the oldest baseline")
        #expect(expected.intent == W.five.merged(with: .label(.yellow)))
        #expect(try Data(contentsOf: url) == start, "the rewrite failed")
        // Another photo's change: its append saves the fold first.
        try j.record(.label(.red), at: Self.q, photo: J.photo, baseline: Self.green4)
        let after = try Data(contentsOf: url)
        for cut in after.indices where cut >= start.count && after[cut] == UInt8(ascii: "\n") {
            let copy = dir.appending(path: "cut-\(cut).log")
            try after.prefix(cut + 1).write(to: copy)
            let loaded = try PendingScoresJournal(url: copy).records
            #expect(loaded[paths[2]] == expected, "cut after byte \(cut)")
            #expect(loaded[paths[2]]?.location.folder == third, "cut after byte \(cut)")
        }
    }

    /// Compaction keeps the unreadable line after the record it may have
    /// removed, so a newer build reading the file still applies it last.
    @Test func compactionKeepsEveryLineInItsPlace() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        let first = try line(W.five, at: Self.p)
        try (first + Self.unreadable).write(to: url)
        let j = try PendingScoresJournal(url: url, compactAfter: 2)
        // Compaction runs before an append, once the file holds twice the
        // live lines (6 here): the fifth append compacts, then adds its line.
        for r in ["1", "2", "3", "4", "5"] { try j.record(SidecarIntent(rating: .some(r)), at: Self.q, photo: J.photo, baseline: Self.green4) }
        let lines = try Data(contentsOf: url).split(separator: UInt8(ascii: "\n")).map { Data($0) + Data("\n".utf8) }
        #expect(lines.count == 4, "compacted: P, the unreadable line, Q; then Q's new line")
        #expect(lines.firstIndex(of: Self.unreadable) == 1, "still after P's record")
        let again = try PendingScoresJournal(url: url)
        #expect(again.records[Self.p]?.replay(photo: J.photo, onDisk: Self.green4) == .unidentified)
        #expect(again.records[Self.q]?.intent == SidecarIntent(rating: .some("5")))
    }

    /// A torn last line (the app died mid-append) is cut off at open, so it
    /// never becomes an unreadable line that would make records uncertain.
    @Test func aTornLastLineIsCutOffWhenTheJournalOpens() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        let whole = try line(W.five, at: Self.p)
        let next = try line(.label(.red), at: Self.q)
        try (whole + next.prefix(next.count / 2)).write(to: url)
        let j = try PendingScoresJournal(url: url)
        #expect(try Data(contentsOf: url) == whole)
        try j.record(.label(.red), at: Self.q, photo: J.photo, baseline: Self.green4)
        let again = try PendingScoresJournal(url: url)
        #expect(again.records[Self.p]?.replay(photo: J.photo, onDisk: Self.green4) == .write, "still certain")
        #expect(again.records.count == 2)
    }

    /// The cut fails: the journal doesn't open (rating is off), and the file
    /// is left as it was.
    @Test func aTornLineThatCantBeCutOffKeepsTheJournalClosed() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "journal.log")
        let data = try line(W.five, at: Self.p) + Data("v1 abc".utf8)
        try data.write(to: url)
        #expect(throws: PendingScoresJournal.Failure.self) {
            _ = try PendingScoresJournal(url: url, faults: { $0 == .truncate ? EIO : nil })
        }
        #expect(try Data(contentsOf: url) == data)
    }

    typealias W = SidecarWriterTests
    typealias Share = ReconnectedShareTests
}
