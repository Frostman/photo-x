import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXSidecar

/// The journal lives in a scratch folder under the system temp directory.
struct PendingScoresTests {
    let dir: URL
    var url: URL { dir.appending(path: "pending-scores.log") }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "photox-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static let location = SidecarWriterTests.location()
    static let other = SidecarWriterTests.location("DSC00002.xmp")
    static let photo = PhotoCheck(captureTime: CaptureTime(year: 2025, month: 1, day: 2, hour: 3, minute: 4, second: 5,
                                                           subsecondDigits: "123"), imageSize: 50_000_000)
    static let green4 = SidecarFields(rating: "4", label: "Green")

    @Test func recordsSurviveReopeningAndMergePerPhoto() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let j = try PendingScoresJournal(url: url)
        try j.record(.rating(of: Score(rating: Rating(5)!)), at: Self.location, photo: Self.photo, baseline: Self.green4)
        try j.record(.label(.red), at: Self.location, photo: Self.photo, baseline: .empty)
        try j.record(.rating(of: Score(isRejected: true)), at: Self.other, photo: Self.photo, baseline: .empty)
        let again = try PendingScoresJournal(url: url)
        #expect(again.records == j.records)
        let r = try #require(again.records[Self.location])
        #expect(r.intent == SidecarIntent(rating: .some("5"), label: .some("Red")))
        #expect(r.baseline == Self.green4, "the first baseline stays until a write is confirmed")
    }

    @Test func confirmedFieldsGoAndEmptyRecordsAreRemoved() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let j = try PendingScoresJournal(url: url)
        try j.record(.score(Score(rating: Rating(5)!, label: .red)), at: Self.location, photo: Self.photo, baseline: Self.green4)
        try j.confirm(Self.location, onDisk: SidecarFields(rating: "5", label: "Green"))
        #expect(j.records[Self.location]?.intent == SidecarIntent(label: .some("Red")))
        #expect(j.records[Self.location]?.baseline == SidecarFields(rating: "5", label: "Green"))
        try j.confirm(Self.location, onDisk: SidecarFields(rating: "5", label: "Red"))
        #expect(j.records.isEmpty)
        #expect(try PendingScoresJournal(url: url).records.isEmpty)
    }

    @Test func aTornLastLineIsSkippedAndTheNextAppendStillReads() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let j = try PendingScoresJournal(url: url)
        try j.record(.label(.blue), at: Self.location, photo: Self.photo, baseline: .empty)
        // The app died halfway through the next append.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("v1 0123456789abcdef {\"record\":{\"loc".utf8))
        try handle.close()
        let reopened = try PendingScoresJournal(url: url)
        #expect(reopened.records[Self.location]?.intent == .label(.blue))
        try reopened.record(.label(.purple), at: Self.other, photo: Self.photo, baseline: .empty)
        let third = try PendingScoresJournal(url: url)
        #expect(third.records.count == 2)
        #expect(third.records[Self.other]?.intent == .label(.purple))
    }

    @Test func damagedAndForeignLinesNeverLoseTheRest() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let j = try PendingScoresJournal(url: url, compactAfter: 4)
        try j.record(.label(.blue), at: Self.location, photo: Self.photo, baseline: .empty)
        // A line from a newer build, and a damaged one.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("v2 abc {\"future\":true}\nv1 deadbeefdeadbeef {\"removed\":{}}\n".utf8))
        try handle.close()
        let k = try PendingScoresJournal(url: url, compactAfter: 4)
        #expect(k.records[Self.location]?.intent == .label(.blue))
        // Enough changes to compact; the foreign line must survive it.
        for round in 0 ..< 3 {
            for stars in 1 ... 5 {
                try k.record(.rating(of: Score(rating: Rating(stars)!)), at: Self.other, photo: Self.photo, baseline: .empty)
            }
            _ = round
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("v2 abc {\"future\":true}"))
        #expect(text.split(separator: "\n").count < 15, "compacted")
        let after = try PendingScoresJournal(url: url)
        #expect(after.records[Self.location]?.intent == .label(.blue))
        #expect(after.records[Self.other]?.intent == .rating(of: Score(rating: Rating(5)!)))
    }

    @Test func aJournalThatCantBeSavedRefusesTheChange() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        // A read-only folder: the journal opens (no file yet) but can't save.
        let locked = dir.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let j = try PendingScoresJournal(url: locked.appending(path: "pending-scores.log"))
        #expect(throws: PendingScoresJournal.Failure.self) {
            try j.record(.label(.red), at: Self.location, photo: Self.photo, baseline: .empty)
        }
        #expect(j.records.isEmpty)
        // A journal path that can't even be opened fails closed too.
        let blocker = dir.appending(path: "blocked")
        try Data().write(to: blocker)
        #expect(throws: PendingScoresJournal.Failure.self) {
            _ = try PendingScoresJournal(url: blocker.appending(path: "pending-scores.log"))
        }
    }

    @Test func replayDecisions() {
        let r = PendingScore(location: Self.location, photo: Self.photo, intent: .score(Score(rating: Rating(5)!, label: .red)),
                             baseline: Self.green4, updated: .now)
        #expect(r.replay(photo: Self.photo, onDisk: SidecarFields(rating: "5", label: "Red")) == .done)
        #expect(r.replay(photo: Self.photo, onDisk: Self.green4) == .write)
        #expect(r.replay(photo: Self.photo, onDisk: SidecarFields(rating: "1")) == .changedElsewhere(onDisk: SidecarFields(rating: "1")))
        #expect(r.replay(photo: PhotoCheck(captureTime: Self.photo.captureTime, imageSize: 1), onDisk: Self.green4) == .differentPhoto)
        #expect(r.replay(photo: nil, onDisk: .empty) == .differentPhoto)
    }

    @Test func intentsRoundTripThroughJSON() throws {
        for intent in [SidecarIntent(), .label(nil), .label(.red), SidecarIntent(rating: .some("-1"), label: .some(nil))] {
            let data = try JSONEncoder().encode(intent)
            #expect(try JSONDecoder().decode(SidecarIntent.self, from: data) == intent)
        }
    }
}
