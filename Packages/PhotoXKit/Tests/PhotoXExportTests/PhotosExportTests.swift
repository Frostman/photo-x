import Foundation
import PhotoXFiles
import PhotoXModel
import Synchronization
import Testing
@testable import PhotoXExport

/// A Photos library that keeps what it's given.
/// Photos that never answers (busy or stuck): `add` waits until released.
final class SilentLibrary: PhotosLibrary {
    private let released = Mutex(false)
    func release() { released.withLock { $0 = true } }
    func add(_ data: Data, name: String, stars: Int, keywords: [String], withScore: Bool, album: String?) async throws -> String {
        while !released.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(20)) }
        return "late"
    }
    func refusedScore(_ error: any Error) -> Bool { false }
    func addedNothing(_ error: any Error) -> Bool { false }
}

final class FakeLibrary: PhotosLibrary {
    struct Added: Equatable {
        var name: String
        var bytes: Int
        var stars: Int
        var keywords: [String]
        var album: String?
    }

    struct Refused: Error {}
    /// Photos refused the photo: nothing was added.
    struct Broken: Error {}
    /// Photos may have added it (it said yes, but gave no asset).
    struct Unclear: Error {}

    private let state = Mutex<(added: [Added], refuseScore: Bool, failOn: String?, unclear: Bool)>(([], false, nil, false))

    init(refuseScore: Bool = false, failOn: String? = nil, unclear: Bool = false) {
        state.withLock { $0.refuseScore = refuseScore; $0.failOn = failOn; $0.unclear = unclear }
    }

    var added: [Added] { state.withLock { $0.added } }

    func add(_ data: Data, name: String, stars: Int, keywords: [String], withScore: Bool, album: String?) async throws -> String {
        try state.withLock { s in
            if s.failOn == name { if s.unclear { throw Unclear() } else { throw Broken() } }
            if withScore, s.refuseScore { throw Refused() }
            s.added.append(Added(name: name, bytes: data.count, stars: withScore ? stars : 0, keywords: withScore ? keywords : [], album: album))
            return "asset-\(s.added.count)"
        }
    }

    func refusedScore(_ error: any Error) -> Bool { error is Refused }
    func addedNothing(_ error: any Error) -> Bool { error is Broken || error is Refused }
}

struct PhotosExportTests {
    let fs = LocalFileSystem()

    func item(_ s: Scratch, _ name: String, bytes: Int = 100, score: Score = .none, sub: String? = "12") throws -> PhotosItem {
        let file = try s.file(name, bytes: bytes)
        return PhotosItem(file: file, captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 9, minute: 14, second: 2, subsecondDigits: sub),
                          score: score)
    }

    @Test func starsAndLabelsBecomeRatingAndKeywords() throws {
        let s = try Scratch()
        let a = try item(s, "DSC00001.HIF", score: Score(rating: Rating(4)!, label: .green))
        #expect(a.stars == 4 && a.keywords == ["photox-green"])
        let rejected = try item(s, "DSC00002.HIF", score: Score(isRejected: true))
        #expect(rejected.stars == 0 && rejected.keywords.isEmpty)
        #expect(a.key.hasPrefix("dsc00001.hif|100|2026-12-05T09:14:02.12"))
        let utc = PhotosItem(file: a.file, captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 9, minute: 0, second: 0, utcOffsetMinutes: -480),
                             score: .none)
        #expect(utc.captureDate()!.formatted(.iso8601) == "2026-12-05T17:00:00Z")
    }

    @Test func planTakesTheHIFOrJPGAndSaysWhoHasNone() {
        let f = { (n: String) in PhotoFile(fingerprint: FileFingerprint(name: n, size: 10, modificationTimeNanos: 0), role: .compressed) }
        let plan = PhotosPlan([(Photo(stem: "A", compressed: f("A.HIF")), nil, .none),
                               (Photo(stem: "B", raw: PhotoFile(fingerprint: FileFingerprint(name: "B.ARW", size: 9, modificationTimeNanos: 0), role: .raw)), nil, .none)])
        #expect(plan.items.map(\.file.name) == ["A.HIF"] && plan.withoutImage == ["B"] && plan.bytes == 10)
    }

    @Test func addsEachPhotoOnceAndRemembersIt() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF", bytes: 300, score: Score(rating: Rating(5)!, label: .red)),
                     try item(s, "DSC00002.JPG", bytes: 200)]
        let recordURL = s.root.appending(path: "record.log")
        let library = FakeLibrary()
        let first = await PhotosExporter.run(items, from: s.source, album: "album-1", record: PhotosRecord(url: recordURL), library: library, read: fs)
        #expect(first.added == 2 && first.failure == nil && !first.scoreRefused)
        #expect(library.added == [.init(name: "DSC00001.HIF", bytes: 300, stars: 5, keywords: ["photox-red"], album: "album-1"),
                                  .init(name: "DSC00002.JPG", bytes: 200, stars: 0, keywords: [], album: "album-1")])

        // Read back from disk: the next export skips both.
        let again = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: recordURL), library: library, read: fs)
        #expect(again.added == 0 && again.alreadyThere == 2 && library.added.count == 2)

        // Same name, another photo (other size): it goes.
        let other = try item(s, "DSC00001.HIF", bytes: 301)
        let third = await PhotosExporter.run([other], from: s.source, album: nil, record: PhotosRecord(url: recordURL), library: library, read: fs)
        #expect(third.added == 1)
    }

    @Test func addAgainSendsThoseSentBeforeButNotThoseInTheAlbum() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF", bytes: 300), try item(s, "DSC00002.JPG", bytes: 200),
                     try item(s, "DSC00003.HIF", bytes: 100)]
        let recordURL = s.root.appending(path: "record.log")
        let library = FakeLibrary()
        _ = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: recordURL), library: library, read: fs)
        #expect(library.added.count == 3)

        // Deleted in Photos since: sent again, except the one the album has.
        let record = PhotosRecord(url: recordURL)
        let again = await PhotosExporter.run(items, from: s.source, album: "album-1", skip: [items[2].key], addAgain: true,
                                             record: record, library: library, read: fs)
        #expect(again.added == 2 && again.alreadyThere == 1 && again.failure == nil)
        #expect(library.added.suffix(2).map(\.name) == ["DSC00001.HIF", "DSC00002.JPG"])
        #expect(record.state(items[0].key) == .sent && PhotosRecord(url: recordURL).state(items[1].key) == .sent)
    }

    @Test func aRecordCutShortStillReadsAndTakesTheNextLine() throws {
        let s = try Scratch()
        let url = s.root.appending(path: "record.log")
        try Data("a|1|-\tid-1\nb|2|-\tid-2\nc|3|-".utf8).write(to: url)
        let record = PhotosRecord(url: url)
        #expect(record.problem == nil)
        #expect(record.contains("a|1|-") && record.contains("b|2|-") && !record.contains("c|3|-"))
        try record.add("d|4|-", identifier: "id-4")
        #expect(PhotosRecord(url: url).state("d|4|-") == .sent, "not glued to the cut-off line")
        // A broken UTF-8 byte doesn't hide the rest.
        try Data([0x61, 0xC3, 0x09, 0x78, 0x0A] + Array("e|5|-\tid-5\n".utf8)).write(to: url)
        #expect(PhotosRecord(url: url).state("e|5|-") == .sent)
    }

    @Test func sendingWithoutAnAnswerIsMaybe() throws {
        let s = try Scratch()
        let url = s.root.appending(path: "record.log")
        let record = PhotosRecord(url: url)
        try record.sending("a|1|-")
        #expect(record.state("a|1|-") == .maybe && PhotosRecord(url: url).state("a|1|-") == .maybe)
        try record.add("a|1|-", identifier: "id-1")
        #expect(PhotosRecord(url: url).state("a|1|-") == .sent)
        #expect(PhotosRecord(url: s.root.appending(path: "missing.log")).problem == nil)
        #expect(PhotosRecord(url: s.root).problem != nil, "a folder isn't a readable record")
    }

    @Test func refusedStarsGoAgainWithoutThem() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF", score: Score(rating: Rating(3)!, label: nil)), try item(s, "DSC00002.HIF", score: Score(rating: Rating(2)!, label: nil))]
        let library = FakeLibrary(refuseScore: true)
        let outcome = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: s.root.appending(path: "r")), library: library, read: fs)
        #expect(outcome.added == 2 && outcome.scoreRefused && library.added.allSatisfy { $0.stars == 0 })
    }

    @Test func stopsOnStopAndOnTheFirstError() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF"), try item(s, "DSC00002.HIF"), try item(s, "DSC00003.HIF")]
        let first = FakeLibrary()
        let stopped = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: s.root.appending(path: "r1")),
                                               library: first, read: fs,
                                               shouldStop: { first.added.count >= 1 })
        #expect(stopped.stopped && stopped.added == 1)

        let library = FakeLibrary(failOn: "DSC00002.HIF")
        let failed = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: s.root.appending(path: "r2")),
                                              library: library, read: fs)
        #expect(failed.added == 1 && failed.failure?.contains("DSC00002.HIF") == true && library.added.count == 1)

        var changed = items[0]
        changed.file.fingerprint.size += 1
        let gone = await PhotosExporter.run([changed], from: s.source, album: nil, record: PhotosRecord(url: s.root.appending(path: "r3")),
                                            library: FakeLibrary(), read: fs)
        #expect(gone.added == 0 && gone.failure?.contains("changed since the folder was opened") == true)
    }

    /// The capture time comes from the photo's header, which a read error
    /// can leave unread one time and not the next: the same file, sent
    /// with or without it, is the same photo either way.
    @Test func aPhotoSentWithoutItsCaptureTimeIsKnownWithIt() async throws {
        let s = try Scratch()
        let timed = try item(s, "DSC00001.HIF")
        let untimed = PhotosItem(file: timed.file, captureTime: nil, score: .none)
        let other = PhotosItem(file: try s.file("DSC00002.HIF", bytes: 100), captureTime: nil, score: .none)
        let url = s.root.appending(path: "r")
        let library = FakeLibrary()
        _ = await PhotosExporter.run([untimed], from: s.source, album: nil, record: PhotosRecord(url: url), library: library, read: fs)
        let again = await PhotosExporter.run([timed, other], from: s.source, album: nil, record: PhotosRecord(url: url), library: library, read: fs)
        #expect(again.alreadyThere == 1 && again.added == 1, "known by name and size")
        #expect(library.added.map(\.name) == ["DSC00001.HIF", "DSC00002.HIF"])

        // The other way round, and "maybe" too.
        let url2 = s.root.appending(path: "r2")
        try PhotosRecord(url: url2).add(timed.key, identifier: "id-1")
        try PhotosRecord(url: url2).sending(other.key)
        let record = PhotosRecord(url: url2)
        #expect(record.state(untimed.key) == .sent)
        let otherTimed = PhotosItem(file: other.file, captureTime: timed.captureTime, score: .none)
        #expect(record.state(otherTimed.key) == .maybe)
        // Another size is another photo; two times are two photos.
        var bigger = untimed
        bigger.file.fingerprint.size += 1
        #expect(record.state(bigger.key) == nil)
        let later = PhotosItem(file: timed.file, captureTime: CaptureTime(year: 2026, month: 12, day: 5, hour: 9, minute: 14, second: 3), score: .none)
        #expect(record.state(later.key) == nil)
    }

    /// Photos refused a photo (nothing was added): it isn't "maybe in
    /// Photos", so the next export adds it. A photo Photos may have taken,
    /// or one already noted before, stays as it was.
    @Test func aPhotoPhotosRefusedIsNotMaybeThere() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF"), try item(s, "DSC00002.HIF")]
        let url = s.root.appending(path: "r")
        let record = PhotosRecord(url: url)
        let failed = await PhotosExporter.run(items, from: s.source, album: nil, record: record,
                                              library: FakeLibrary(failOn: "DSC00002.HIF"), read: fs)
        #expect(failed.added == 1 && failed.failure?.contains("DSC00002.HIF") == true)
        #expect(record.state(items[1].key) == nil && PhotosRecord(url: url).state(items[1].key) == nil)
        let library = FakeLibrary()
        let next = await PhotosExporter.run(items, from: s.source, album: nil, record: PhotosRecord(url: url), library: library, read: fs)
        #expect(next.added == 1 && next.alreadyThere == 1 && library.added.map(\.name) == ["DSC00002.HIF"])

        // Sent before, sent again (deleted in Photos), refused: still sent.
        _ = await PhotosExporter.run([items[0]], from: s.source, album: nil, addAgain: true, record: PhotosRecord(url: url),
                                     library: FakeLibrary(failOn: "DSC00001.HIF"), read: fs)
        #expect(PhotosRecord(url: url).state(items[0].key) == .sent)

        // Maybe there from an earlier run: stays maybe.
        let other = try item(s, "DSC00003.HIF")
        try PhotosRecord(url: url).sending(other.key)
        _ = await PhotosExporter.run([other], from: s.source, album: nil, addAgain: true, record: PhotosRecord(url: url),
                                     library: FakeLibrary(failOn: "DSC00003.HIF"), read: fs)
        #expect(PhotosRecord(url: url).state(other.key) == .maybe)

        // Photos may have added it: maybe.
        let unclear = try item(s, "DSC00004.HIF")
        let record2 = PhotosRecord(url: url)
        _ = await PhotosExporter.run([unclear], from: s.source, album: nil, record: record2,
                                     library: FakeLibrary(failOn: "DSC00004.HIF", unclear: true), read: fs)
        #expect(record2.state(unclear.key) == .maybe && PhotosRecord(url: url).state(unclear.key) == .maybe)
    }

    /// The page asks for every photo several times a render: a photo
    /// without a capture time is looked up by its file, not by reading
    /// the whole record.
    @Test func lookingUpAPhotoWithoutATimeIsQuick() throws {
        let s = try Scratch()
        let url = s.root.appending(path: "r")
        let lines = (0 ..< 20_000).map { "dsc\($0).hif|100|2026-12-05T09:14:02\tid-\($0)\n" }.joined()
        try Data(lines.utf8).write(to: url)
        let record = PhotosRecord(url: url)
        let clock = ContinuousClock()
        var sent = 0
        let untimed = clock.measure {
            for i in 0 ..< 20_000 where record.state("dsc\(i).hif|100|-") == .sent { sent += 1 }
        }
        let timed = clock.measure {
            for i in 0 ..< 20_000 where record.state("dsc\(i).hif|100|2026-12-05T09:14:02") == .sent { sent += 1 }
        }
        #expect(sent == 40_000)
        // Against the same number of exact look-ups, with room for a busy
        // machine (reading the whole record each time took seconds).
        #expect(untimed < timed * 10 + .seconds(1), "\(untimed) against \(timed)")
        // Taken back: no longer found by its file either.
        try record.sending("new.hif|5|2026-12-05T09:14:02")
        #expect(record.state("new.hif|5|-") == .maybe)
        try record.refused("new.hif|5|2026-12-05T09:14:02")
        #expect(record.state("new.hif|5|-") == nil)
    }

    /// A refusal is written as `-<TAB>key`: a build from before refusals
    /// reads that as a "sent" photo named "-", which nothing matches, and
    /// keeps the photo "maybe" (never "sent", which would hide it).
    @Test func aRefusalLineIsSafeForOlderBuilds() throws {
        let s = try Scratch()
        let url = s.root.appending(path: "r")
        let record = PhotosRecord(url: url)
        try record.sending("a|1|-")
        try record.refused("a|1|-")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines == ["a|1|-\t~", "-\ta|1|-"])
        #expect(PhotosRecord(url: url).state("a|1|-") == nil)
        // The earlier form `key<TAB>-` (a build between) reads as refused too.
        try Data("c|3|-\t~\nc|3|-\t-\n".utf8).write(to: url)
        #expect(PhotosRecord(url: url).state("c|3|-") == nil)
        // A refusal never takes back a photo noted as sent.
        try Data("b|2|-\tid-2\n-\tb|2|-\n".utf8).write(to: url)
        #expect(PhotosRecord(url: url).state("b|2|-") == .sent)
    }

    /// A "sending" note that can't be written leaves the photo as it was.
    @Test func aSendingNoteThatFailsLeavesNoMark() throws {
        let s = try Scratch()
        let blocker = s.root.appending(path: "file")
        try Data("x".utf8).write(to: blocker)
        let record = PhotosRecord(url: blocker.appending(path: "r"))
        #expect(throws: (any Error).self) { try record.sending("a|1|-") }
        #expect(record.state("a|1|-") == nil)
    }

    /// Photos doesn't answer: Stop still stops at once, and the photo
    /// handed over is "maybe" in the record.
    @Test func stopWorksWhilePhotosIsBusy() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF"), try item(s, "DSC00002.HIF")]
        let library = SilentLibrary()
        defer { library.release() }
        let record = PhotosRecord(url: s.root.appending(path: "r"))
        let stop = Mutex(false)
        let run = Task {
            await PhotosExporter.run(items, from: s.source, album: nil, record: record, library: library, read: fs,
                                     shouldStop: { stop.withLock { $0 } })
        }
        while record.state(items[0].key) == nil { try await Task.sleep(for: .milliseconds(10)) }
        stop.withLock { $0 = true }
        let started = ContinuousClock.now
        let outcome = await run.value
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(outcome.stopped && outcome.added == 0 && outcome.failure == nil)
        #expect(record.state(items[0].key) == .maybe && record.state(items[1].key) == nil)
    }

    @Test func aPhotosThatDoesntAnswerTimesOut() async throws {
        let s = try Scratch()
        let items = [try item(s, "DSC00001.HIF"), try item(s, "DSC00002.HIF")]
        let library = SilentLibrary()
        defer { library.release() }
        let record = PhotosRecord(url: s.root.appending(path: "r"))
        let outcome = await PhotosExporter.run(items, from: s.source, album: nil, record: record, library: library, read: fs,
                                               answerWithin: .milliseconds(300))
        #expect(outcome.added == 0 && !outcome.stopped)
        #expect(outcome.failure?.contains("didn’t answer while adding DSC00001.HIF") == true)
        #expect(record.state(items[0].key) == .maybe && record.state(items[1].key) == nil, "nothing more was handed over")
    }
}
