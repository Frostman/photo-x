import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
import PhotoXIndexing
import PhotoXSidecar
@testable import PhotoXMobile

/// The viewer's burst position and ⌘← / ⌘→, with and without a filter.
struct ViewerBurstTests {
    typealias F = BurstDetector.Frame
    // 0 single · 1–4 burst A (4) · 5 single · 6–8 burst B (3) · 9 single
    static let bursts = Bursts(frames: [
        F(time: 0, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
        F(time: 10, fileIndex: 0, sequenceNumber: 1, releaseMode: 2), F(time: 10.2, fileIndex: 1, sequenceNumber: 2, releaseMode: 2),
        F(time: 10.4, fileIndex: 2, sequenceNumber: 3, releaseMode: 2), F(time: 10.6, fileIndex: 3, sequenceNumber: 4, releaseMode: 2),
        F(time: 20, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
        F(time: 30, fileIndex: 0, sequenceNumber: 1, releaseMode: 2), F(time: 30.2, fileIndex: 1, sequenceNumber: 2, releaseMode: 2),
        F(time: 30.4, fileIndex: 2, sequenceNumber: 3, releaseMode: 2),
        F(time: 40, fileIndex: 0, sequenceNumber: 0, releaseMode: 0),
    ])
    static let all = Array(0 ..< 10)

    @Test func thePillCountsTheBurstsFrames() {
        #expect(Self.bursts.ranges == [1 ..< 5, 6 ..< 9])
        #expect(ViewerModel.burstPlace(of: 3, shown: Self.all, bursts: Self.bursts)! == (3, 4))
        #expect(ViewerModel.burstPlace(of: 0, shown: Self.all, bursts: Self.bursts) == nil)
        // A filter hiding frames 2 and 4: frame 3 is the 2nd of 2 shown.
        let shown = [0, 1, 3, 5, 6, 7, 8, 9]
        #expect(ViewerModel.burstPlace(of: 3, shown: shown, bursts: Self.bursts)! == (2, 2))
        // On a frame the filter no longer shows (it stays on screen).
        #expect(ViewerModel.burstPlace(of: 2, shown: shown, bursts: Self.bursts)! == (1, 2))
    }

    @Test func commandArrowsJumpToTheNextOrPreviousBurstsFirstFrame() {
        let target = { (from: Int, forward: Bool, shown: [Int]) in
            ViewerModel.burstTarget(from: from, forward: forward, shown: shown, bursts: Self.bursts)
        }
        #expect(target(0, true, Self.all) == 1)
        #expect(target(2, true, Self.all) == 6, "from inside a burst, the next one")
        #expect(target(5, true, Self.all) == 6)
        #expect(target(7, true, Self.all) == nil, "no burst after the last")
        #expect(target(7, false, Self.all) == 1, "back: the previous burst's first frame, not this one's")
        #expect(target(5, false, Self.all) == 1)
        #expect(target(2, false, Self.all) == nil)
        // A filter hiding burst B's first frame: its first shown frame.
        #expect(target(3, true, [0, 1, 2, 3, 4, 5, 7, 8, 9]) == 7)
        // A burst with no shown frame is skipped.
        #expect(target(0, true, [0, 5, 6, 7, 8, 9]) == 6)
    }
}

/// The grid's burst bars: which shown frames join, and their counts.
struct GridBurstMarkTests {
    typealias Mark = WindowModel.Shoot.BurstMark

    @Test func everyShownFrameOfABurstIsMarked() {
        let marks = WindowModel.Shoot.marks(shown: ViewerBurstTests.all, bursts: ViewerBurstTests.bursts)
        #expect(marks[0] == nil && marks[5] == nil && marks[9] == nil, "single shots have no bar")
        #expect(marks[1] == Mark(joinsPrevious: false, joinsNext: true, frame: 1, count: 4))
        #expect(marks[4] == Mark(joinsPrevious: true, joinsNext: false, frame: 4, count: 4))
        #expect(marks[6] == Mark(joinsPrevious: false, joinsNext: true, frame: 1, count: 3))
    }

    @Test func aFilterJoinsTheShownFramesAndCountsThem() {
        // Frames 2 and 3 of burst A hidden; burst B hidden entirely.
        let marks = WindowModel.Shoot.marks(shown: [0, 1, 4, 5, 9], bursts: ViewerBurstTests.bursts)
        #expect(marks[1] == Mark(joinsPrevious: false, joinsNext: true, frame: 1, count: 2))
        #expect(marks[4] == Mark(joinsPrevious: true, joinsNext: false, frame: 2, count: 2))
        #expect(marks.count == 2)
    }

    @Test func burstsBackToBackStayApart() {
        typealias F = BurstDetector.Frame
        let bursts = Bursts(frames: [
            F(time: 0, fileIndex: 0, sequenceNumber: 3, releaseMode: 2), F(time: 0.2, fileIndex: 1, sequenceNumber: 4, releaseMode: 2),
            F(time: 0.584, fileIndex: 0, sequenceNumber: 2, releaseMode: 2), F(time: 0.784, fileIndex: 1, sequenceNumber: 3, releaseMode: 2),
        ])
        let marks = WindowModel.Shoot.marks(shown: [0, 1, 2, 3], bursts: bursts)
        #expect(marks[1]?.joinsNext == false && marks[2]?.joinsPrevious == false)
        #expect(marks[2]?.frame == 1 && marks[2]?.count == 2)
    }
}

/// The UI tests' burst fixture reads back as bursts.
struct BurstFixtureTests {
    @Test func theBurstFixtureIndexesIntoBursts() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 12, folderName: "BurstFixture-\(UUID().uuidString)", bursts: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let index = try await Indexer.index(dir, using: LocalFileSystem())
        #expect(index.photos.count == 12)
        #expect(index.photos[1].metadata?.sony?.releaseMode == 2)
        #expect(Bursts(index.photos).ranges == [1 ..< 5, 6 ..< 9, 9 ..< 11])
    }
}

/// G: keep this frame, reject the burst's other shown frames.
@MainActor
struct RejectRestTests {
    func open(_ settings: (AppSettings) -> Void = { _ in }) async throws -> (WindowModel, URL, URL) {
        let id = UUID().uuidString
        let dir = try TestLaunch.makeSyntheticFolder(count: 12, folderName: "RejectRest-\(id)", bursts: true)
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        let defaults = UserDefaults(suiteName: "RejectRest-\(id)")!
        let model = WindowModel(journalURL: journal, labsURL: nil, cardTestURL: nil, defaults: defaults)
        settings(model.settings)
        await model.open(dir)
        return (model, dir, journal)
    }

    func ratings(_ dir: URL) async throws -> [String: String] {
        let index = try await Indexer.index(dir, using: LocalFileSystem())
        var out: [String: String] = [:]
        for p in index.photos { if let r = p.sidecar.fields?.rating { out[p.photo.stem] = r } }
        return out
    }

    /// A frame that can't be scored now (an earlier unsaved change under
    /// its name may be another photo's) is left alone, and G says so.
    @Test func framesThatCantBeScoredAreSkippedAndCounted() async throws {
        let id = UUID().uuidString
        let dir = try TestLaunch.makeSyntheticFolder(count: 12, folderName: "RejectRest-\(id)", bursts: true)
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: journal) }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        try PendingScoresJournal(url: journal).record(.label(.red), at: SidecarLocation(folder: dir, volume: volume, sidecarName: "DSC00004.xmp"),
                                                      photo: PhotoCheck(captureTime: nil, imageSize: 1), baseline: .empty)
        let model = WindowModel(journalURL: journal, labsURL: nil, cardTestURL: nil,
                                defaults: UserDefaults(suiteName: "RejectRest-\(id)")!)
        await model.open(dir)
        #expect(await model.rejectRest(of: "dsc00002") == 2)
        await model.queue.idle()
        let r = try await ratings(dir)
        #expect(r["DSC00003"] == "-1" && r["DSC00004"] == nil && r["DSC00005"] == "-1")
        #expect(model.lastError == "1 frame wasn’t rejected. \(WindowModel.earlierChangeBlocks)")
        // Closing the shoot takes its message with it: the next shoot
        // never opens on an old "not rejected" alert.
        model.close()
        #expect(model.lastError == nil)
    }

    /// Frames skipped for different reasons: G names each reason once, and
    /// keeps a refusal from a frame it did try (here: the change couldn't
    /// be saved on the device).
    @Test func skippedFramesNameEachReasonAndKeepARefusal() async throws {
        let id = UUID().uuidString
        let dir = try TestLaunch.makeSyntheticFolder(count: 12, folderName: "RejectRest-\(id)", bursts: true)
        let journal = FileManager.default.temporaryDirectory.appending(path: "journal-\(id).log")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: journal)
        }
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: dir))
        try PendingScoresJournal(url: journal).record(.label(.red), at: SidecarLocation(folder: dir, volume: volume, sidecarName: "DSC00004.xmp"),
                                                      photo: PhotoCheck(captureTime: nil, imageSize: 1), baseline: .empty)
        try Data("not xmp".utf8).write(to: dir.appending(path: "DSC00005.xmp"))
        let model = WindowModel(journalURL: journal, labsURL: nil, cardTestURL: nil,
                                defaults: UserDefaults(suiteName: "RejectRest-\(id)")!)
        await model.open(dir)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: journal.path)
        #expect(await model.rejectRest(of: "dsc00002") == 0)
        let message = try #require(model.lastError)
        #expect(message.hasPrefix("2 frames weren’t rejected."))
        #expect(message.contains(WindowModel.earlierChangeBlocks))
        #expect(message.contains("This photo’s sidecar can’t be read"))
        #expect(message.contains("Couldn’t save the change on this device"), "the tried frame's refusal is kept")
    }

    // Burst A is DSC00002–05 (positions 1–4).
    @Test func starsProtectAFrameALabelDoesnt() async throws {
        let (model, dir, journal) = try await open()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: journal) }
        #expect(await model.score(.setRating(Rating(4)!), photo: "dsc00003"))
        #expect(await model.score(.setLabel(.red), photo: "dsc00004"))
        #expect(model.rejectRestTargets(of: "dsc00002") == ["dsc00004", "dsc00005"])
        #expect(await model.rejectRest(of: "dsc00002") == 2)
        await model.queue.idle()
        let r = try await ratings(dir)
        #expect(r["DSC00002"] == nil && r["DSC00003"] == "4" && r["DSC00004"] == "-1" && r["DSC00005"] == "-1")
        #expect(r["DSC00001"] == nil && r["DSC00006"] == nil, "nothing outside the burst")
        #expect(model.rejectRestTargets(of: "dsc00002").isEmpty, "nothing left to reject")
        #expect(model.rejectRestTargets(of: "dsc00001").isEmpty, "a single shot has no rest")
    }

    /// A frame starred while G is still writing keeps its stars (each frame
    /// is checked again in its turn), and a second G waits for none.
    @Test func aFrameStarredDuringGIsLeftAlone() async throws {
        let (model, dir, journal) = try await open()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: journal) }
        async let g = model.rejectRest(of: "dsc00002")
        // Queued behind G's first write, before its last.
        async let star = model.score(.setRating(Rating(5)!), photo: "dsc00005")
        async let second = model.rejectRest(of: "dsc00003")
        let (rejected, starred, other) = await (g, star, second)
        #expect(starred && rejected == 2 && other == 0)
        await model.queue.idle()
        let r = try await ratings(dir)
        #expect(r["DSC00003"] == "-1" && r["DSC00004"] == "-1" && r["DSC00005"] == "5" && r["DSC00002"] == nil)
    }

    @Test func allOtherFramesWhenTheSettingSaysSoButNeverHiddenOnes() async throws {
        let (model, dir, journal) = try await open { $0.gRejectsAll = true }
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: journal) }
        #expect(await model.score(.setRating(Rating(4)!), photo: "dsc00003"))
        #expect(await model.score(.setRating(Rating(2)!), photo: "dsc00005"))
        // Show only 4★: DSC00005 (2★) is hidden, so G leaves it alone.
        model.filter = PhotoFilter(kinds: [.stars(4), .unrated])
        #expect(model.rejectRestTargets(of: "dsc00002") == ["dsc00003", "dsc00004"])
        #expect(await model.rejectRest(of: "dsc00002") == 2)
        await model.queue.idle()
        let r = try await ratings(dir)
        #expect(r["DSC00003"] == "-1" && r["DSC00004"] == "-1" && r["DSC00005"] == "2")
    }
}
