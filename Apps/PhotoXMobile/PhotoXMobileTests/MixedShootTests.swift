import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// Photos and videos in one shoot (`TestLaunch.makeMixedCard`).
@MainActor struct MixedShootTests {
    static let inTime = ["100/DSC00001", "C0001", "100/DSC00002", "101/DSC00001", "C0004", "101/DSC00002"]
    static let byFolder = ["100/DSC00001", "100/DSC00002", "101/DSC00001", "101/DSC00002", "C0001", "C0004"]
    static let clip = Photo.id(folder: "PRIVATE/M4ROOT/CLIP", stem: "C0001")

    @MainActor final class Card {
        let url: URL
        let journal: URL
        let app: AppModel
        let window: WindowModel

        init() async throws {
            let id = UUID().uuidString
            url = try await TestLaunch.makeMixedCard(folderName: "MixedShootTests-\(id)")
            journal = FileManager.default.temporaryDirectory.appending(path: "MixedShootTests-\(id).log")
            app = AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
            window = app.window(for: "one")
            await window.open(url)
        }

        isolated deinit {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: journal)
        }

        var shoot: WindowModel.Shoot {
            get throws {
                guard case .shoot(let shoot) = window.screen else { throw CancellationError() }
                return shoot
            }
        }
        var names: [String] { get throws { try shoot.shownPhotos.map { window.shownName($0.photo) } } }
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(20) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func inTheOrderTheyWereTaken() async throws {
        let card = try await Card()
        defer { card.window.close() }
        #expect(try card.names == Self.inTime)
        #expect(try card.shoot.clips == 2 && card.shoot.groups.map(\.title) == ["100MSDCF", "101MSDCF", "Videos"])
        #expect(CardText.leftOut(try card.shoot.index, name: "") == nil, "nothing left out")
        // The viewer goes from a photo to a video and on.
        card.window.openViewer(at: try card.shoot.index.photos[0].id, screenPixels: 500)
        let viewer = try #require(card.window.viewer)
        viewer.go(by: 1)
        try await until { viewer.clipPlayer != nil }
        viewer.go(by: 1)
        try await until { viewer.clipPlayer == nil && viewer.image != nil }
        #expect(card.window.shownName(viewer.current.photo) == "100/DSC00002")
        card.window.closeViewer(at: viewer.current.id)
    }

    /// Ratings of both kinds, each beside its own file; what's shown and
    /// what waits survives the switch to dividers and back.
    @Test func ratingsAndTheTwoOrders() async throws {
        let card = try await Card()
        let window = card.window
        defer { window.close() }
        let photo = Photo.id(folder: "DCIM/101MSDCF", stem: "DSC00001")
        #expect(await window.score(.setRating(Rating(5)!), photo: Self.clip))
        #expect(await window.score(.setRating(Rating(2)!), photo: photo))
        window.filter = PhotoFilter(kinds: [.stars(5), .stars(2)])
        window.byFolder = true
        #expect(try card.names == ["101/DSC00001", "C0001"] && window.gridSections(of: card.shoot).map(\.group?.title) == ["101MSDCF", "Videos"])
        #expect(try window.gridSections(of: card.shoot).map { [$0.shown, $0.shownClips] } == [[1, 0], [1, 1]])
        #expect(window.currentScore(Self.clip).rating.stars == 5 && window.currentScore(photo).rating.stars == 2)
        window.filter = .none
        #expect(try card.names == Self.byFolder)
        window.folded = ["DCIM/100MSDCF"]
        #expect(try window.gridSections(of: card.shoot).map(\.photos.count) == [0, 2, 2])
        window.byFolder = false
        #expect(try card.names == Self.inTime && window.folded.isEmpty)
        await card.app.queue.idle()
        for path in ["PRIVATE/M4ROOT/CLIP/C0001.xmp", "DCIM/101MSDCF/DSC00001.xmp"] {
            #expect(FileManager.default.fileExists(atPath: card.url.appending(path: path).path), "\(path)")
        }
        // Read afresh, in the order that was chosen.
        window.byFolder = true
        await window.reopen()
        #expect(try card.names == Self.byFolder && window.currentScore(Self.clip).rating.stars == 5)
    }

    /// A folder with both, some of each hidden by the filter.
    @Test func whatAFolderShowsOfEach() async throws {
        let card = try await Card()
        card.window.close()
        let above = FileManager.default.temporaryDirectory.appending(path: "MixedShootTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: above, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: above) }
        try FileManager.default.moveItem(at: card.url, to: above.appending(path: "Card"))
        let window = card.window
        await window.open(above)
        defer { window.close() }
        for id in ["Card/DCIM/100MSDCF/dsc00001", "Card/DCIM/101MSDCF/dsc00001", "Card/PRIVATE/M4ROOT/CLIP/c0001"] {
            #expect(await window.score(.setRating(Rating(4)!), photo: id))
        }
        await card.app.queue.idle()
        window.filter = PhotoFilter(kinds: [.stars(4)])
        #expect(try card.shoot.shown.count == 3 && card.shoot.shownClips == 1)
        let section = try #require(window.gridSections(of: card.shoot).first)
        #expect(section.shown == 3 && section.shownClips == 1 && section.group?.count == 6 && section.group?.clips == 2)
    }

    /// A change that couldn't be saved stays the same photo's in both orders.
    @Test func aWaitingChangeInBothOrders() async throws {
        let card = try await Card()
        let window = card.window
        defer { window.close() }
        let clips = card.url.appending(path: "PRIVATE/M4ROOT/CLIP")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: clips.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clips.path) }
        #expect(await window.score(.setRating(Rating(3)!), photo: Self.clip))
        try await until { window.photoNeedsAttention(Self.clip) }
        window.byFolder = true
        #expect(try card.shoot.statuses.keys.sorted() == [Self.clip] && window.photoNeedsAttention(Self.clip) && window.currentScore(Self.clip).rating.stars == 3)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clips.path)
        await card.app.queue.retryWaiting()
        try await until { card.app.unsettled.isEmpty }
        #expect(try card.shoot.statuses.isEmpty && window.currentScore(Self.clip).rating.stars == 3)
    }

    /// Rated with only its folder open and not saved before the app went
    /// away: there, and saved, when the whole card is opened.
    @Test(arguments: ["PRIVATE/M4ROOT/CLIP", "PRIVATE/M4ROOT"]) func anEarlierRatingFromTheVideosAlone(folder: String) async throws {
        let card = try await Card()
        card.window.close()
        let alone = card.url.appending(path: folder, directoryHint: .isDirectory), clips = card.url.appending(path: "PRIVATE/M4ROOT/CLIP", directoryHint: .isDirectory)
        let clip = try #require(try await Indexer.index(alone, using: LocalFileSystem()).photos.first { $0.photo.stem == "C0001" })
        let volume = try #require(try LocalFileSystem().volumeIdentity(of: clips))
        let journal = FileManager.default.temporaryDirectory.appending(path: "MixedShootTests-earlier-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: journal) }
        try PendingScoresJournal(url: journal).record(.rating(of: Score(rating: Rating(3)!)), at: SidecarLocation(folder: ShootFolder.url(clip.photo.folder, in: alone), volume: volume, stem: "C0001"),
                                                      photo: WindowModel.check(clip), baseline: .empty)
        let app = AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil, reconnectQuiet: .zero)
        let window = app.window(for: "one")
        await window.open(card.url)
        try await until { app.unsettled.isEmpty && window.currentScore(Self.clip).rating.stars == 3 }
        await app.queue.idle()
        #expect(FileManager.default.fileExists(atPath: clips.appending(path: "C0001.xmp").path))
        window.close()
    }

    /// The videos' folder can't be read: the photos keep their names, what
    /// waits there is counted and never called gone, and Try Again brings
    /// it back. A filter for videos doesn't stay on with nothing to show.
    @Test func videosThatCantBeRead() async throws {
        let card = try await Card()
        let window = card.window
        defer { window.close() }
        try FileManager.default.removeItem(at: card.url.appending(path: "DCIM/101MSDCF"))
        let clips = card.url.appending(path: "PRIVATE/M4ROOT/CLIP")
        func lock(_ mode: Int) { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: clips.path) }
        lock(0)
        defer { lock(0o755) }
        #expect(await window.score(.setRating(Rating(3)!), photo: Self.clip))
        try await until { window.photoNeedsAttention(Self.clip) }
        window.filter = PhotoFilter(media: [.video])
        await window.reopen()
        #expect(try card.names == ["DSC00001", "DSC00002"], "one camera folder: names alone")
        #expect(try card.shoot.index.withoutPhotos == ["PRIVATE/M4ROOT/CLIP"] && window.waiting(in: "PRIVATE/M4ROOT/CLIP", of: card.shoot) == 1)
        #expect(try CardText.leftOut(card.shoot.index, name: "") == "videos (couldn’t be read)")
        #expect(try card.shoot.strayChanges.isEmpty && card.shoot.unidentifiedChanges.isEmpty)
        lock(0o755)
        await window.reopen()
        await card.app.queue.retryWaiting()
        try await until { card.app.unsettled.isEmpty }
        #expect(window.currentScore(Self.clip).rating.stars == 3 && FileManager.default.fileExists(atPath: clips.appending(path: "C0001.xmp").path))
    }

    /// A card that has no videos yet has nothing to say about them.
    @Test func aCardWithoutVideos() async throws {
        let card = try await Card()
        defer { card.window.close() }
        card.window.close()
        for folder in ["CLIP", "SUB", "THMBNL"] {
            let url = card.url.appending(path: "PRIVATE/M4ROOT/\(folder)")
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        await card.window.open(card.url)
        let index = try card.shoot.index
        #expect(index.photos.count == 4 && index.card?.videos == nil && CardText.leftOut(index, name: "") == nil)
        #expect(CardText.notes(index.withoutPhotos.map { ($0, index.unreadable.contains($0), 0) }).isEmpty, "nothing said")
        #expect(try card.names == ["100/DSC00001", "100/DSC00002", "101/DSC00001", "101/DSC00002"])
    }

    /// A rating waits for a video, and the videos' folder has none now (or
    /// says so): counted, never called gone, and saved when it's back.
    @Test func videosThatAreGoneForNow() async throws {
        let card = try await Card()
        let window = card.window, fm = FileManager.default
        defer { window.close() }
        let clips = card.url.appending(path: "PRIVATE/M4ROOT/CLIP"), aside = card.url.appending(path: "aside")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: clips.path)
        #expect(await window.score(.setRating(Rating(3)!), photo: Self.clip))
        try await until { window.photoNeedsAttention(Self.clip) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clips.path)
        try fm.moveItem(at: clips, to: aside)
        try fm.createDirectory(at: clips, withIntermediateDirectories: true)
        await window.reopen()
        let shoot = try card.shoot
        #expect(shoot.index.photos.count == 4 && window.waiting(in: "PRIVATE/M4ROOT/CLIP", of: shoot) == 1)
        #expect(shoot.strayChanges.isEmpty && shoot.unidentifiedChanges.isEmpty)
        #expect(shoot.isWithoutPhotos(card.app.unsettled.keys.first))
        #expect(!fm.fileExists(atPath: clips.appending(path: "C0001.xmp").path), "nothing written without its video")
        try fm.removeItem(at: clips)
        try fm.moveItem(at: aside, to: clips)
        await window.reopen()
        await card.app.queue.retryWaiting()
        try await until { card.app.unsettled.isEmpty }
        #expect(window.currentScore(Self.clip).rating.stars == 3 && fm.fileExists(atPath: clips.appending(path: "C0001.xmp").path))
    }

    /// A switch of the order while the viewer is open closes it: it goes by
    /// places.
    @Test func theViewerClosesWhenTheOrderChanges() async throws {
        let card = try await Card()
        defer { card.window.close() }
        card.window.openViewer(at: Self.clip, screenPixels: 500)
        card.window.byFolder = true
        #expect(card.window.viewer == nil && card.window.lastViewed == Self.clip)
    }

    /// A photo folder with a phone's or a broken video in it: it shows, and
    /// the photos keep their order.
    @Test func aStrayVideoAmongPhotos() async throws {
        let card = try await Card()
        card.window.close()
        let folder = card.url.appending(path: "DCIM/100MSDCF", directoryHint: .isDirectory)
        try Data("not a video".utf8).write(to: folder.appending(path: "AAA.MP4"))
        try Data("not a video".utf8).write(to: folder.appending(path: "DSC00002.MP4"))
        await card.window.open(folder)
        defer { card.window.close() }
        let index = try card.shoot.index
        #expect(index.photos.map(\.photo.stem) == ["AAA", "DSC00001", "DSC00002"] && index.photos[0].problem != nil)
        #expect(index.hiddenVideos == 1 && CardText.leftOut(index, name: "") == "1 video with a photo’s name")
    }

    @Test func photosOrVideosOnly() async throws {
        let card = try await Card()
        let window = card.window
        defer { window.close() }
        window.filter.toggle(MediaKind.video)
        #expect(try card.names == ["C0001", "C0004"])
        #expect(try card.shoot.filterCounts.media == [.photo: 4, .video: 2] && card.shoot.filterCounts.folders.count == 1)
        window.filter = PhotoFilter(folders: ["DCIM/101MSDCF"], media: [.photo])
        #expect(try card.names == ["101/DSC00001", "101/DSC00002"])
        // To a folder without dividers: its first photo.
        window.filter = .none
        window.jump(to: try card.shoot.groups[2])
        #expect(window.gridJump == Self.clip)
    }

    /// Everything goes to a folder; Photos gets the photos, and says so.
    @Test func exportsBoth() async throws {
        let card = try await Card()
        let window = card.window
        defer { window.close() }
        #expect(await window.score(.setRating(Rating(4)!), photo: Photo.id(folder: "PRIVATE/M4ROOT/CLIP", stem: "C0004")))
        await card.app.queue.idle()
        window.openExport()
        let page = try #require(window.export)
        #expect(page.noun == .item && page.folders == 3 && page.notIncluded == nil)
        #expect(page.photosPlan.items.count == 4 && page.photosPlan.clips == 2 && page.photosPlan.withoutImage.isEmpty)
        let target = FileManager.default.temporaryDirectory.appending(path: "MixedShootTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: target) }
        page.choose(target)
        try await until { page.sidecars != nil && page.check != nil && page.blocked == nil }
        page.askToConfirm()
        page.start(.skip)
        try await until { page.isDone }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: target.path))
        #expect(names == ["DSC00001-100000.JPG", "DSC00001-100002.JPG", "DSC00002-100002.JPG", "DSC00002-100005.JPG",
                          "C0001.MP4", "C0001M01.XML", "C0001T01.JPG", "C0004.MP4", "C0004M01.XML", "C0004T01.JPG", "C0004S03.MP4", "C0004.xmp"], "\(names.sorted())")
        window.closeExport()
        // The merged folder this makes opens with both again.
        window.close()
        await window.open(target)
        #expect(try card.shoot.index.photos.count == 6 && card.shoot.clips == 2 && card.shoot.groups.isEmpty)
    }
}
