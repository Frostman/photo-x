import CryptoKit
import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
@testable import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// Rating video clips: like photos, in `<clip>.xmp` next to the full MP4,
/// however its folder was opened.
@MainActor struct VideoRatingTests {
    @MainActor final class Setup {
        let root: URL
        let journalURL = FileManager.default.temporaryDirectory.appending(path: "video-ratings-\(UUID().uuidString).log")
        lazy var app = newApp()

        init(_ layout: TestClips.Layout = .m4root, count: Int = 2) async throws {
            root = try await TestClips.makeFolder(count: count, layout: layout, folderName: "VideoRatingTests-\(UUID().uuidString)")
        }

        func newApp() -> AppModel { AppModel(journalURL: journalURL, labsURL: nil, cardTestURL: nil, serversURL: nil) }

        func open(_ url: URL? = nil) async throws -> (WindowModel, WindowModel.Shoot) {
            let window = WindowModel(app: app)
            await window.openVideos(url ?? root)
            guard case .shoot(let shoot) = window.screen else {
                Issue.record("not open: \(window.screen)")
                throw CancellationError()
            }
            return (window, shoot)
        }

        var clip: URL { root.appending(path: "CLIP", directoryHint: .isDirectory) }

        /// Every file under the folder and a digest of its bytes.
        func files() -> [String: String] {
            var out: [String: String] = [:]
            let base = root.resolvingSymlinksInPath().path
            for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])! {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let data = try? Data(contentsOf: url) else { continue }
                out[String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))] = SHA256.hash(data: data).description
            }
            return out
        }

        func end() {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: journalURL)
        }
    }

    func until(_ what: String, _ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else {
                Issue.record("never: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func rating(_ url: URL) -> String? { (try? SidecarEditor.read(Data(contentsOf: url)))?.rating }

    @Test(arguments: [TestClips.Layout.m4root, .merged]) func aRatingGoesNextToTheFullVideoAndNothingElseChanges(layout: TestClips.Layout) async throws {
        let s = try await Setup(layout)
        defer { s.end() }
        let before = s.files()
        let (window, shoot) = try await s.open()
        for (photo, action) in zip(shoot.index.photos, [ScoreAction.setRating(Rating(5)!), .rejectTap]) {
            #expect(window.scoringBlocked(photo.id) == nil)
            #expect(await window.score(action, photo: photo.id))
        }
        await s.app.queue.idle()
        let folder = layout == .m4root ? "CLIP/" : ""
        #expect(rating(s.root.appending(path: "\(folder)C0001.xmp")) == "5")
        #expect(rating(s.root.appending(path: "\(folder)C0002.xmp")) == "-1")
        var after = s.files()
        #expect(after.removeValue(forKey: "\(folder)C0001.xmp") != nil && after.removeValue(forKey: "\(folder)C0002.xmp") != nil)
        #expect(after == before, "every file the camera wrote is untouched, and nothing else was added")
        try await until("saved") { guard case .shoot(let now) = window.screen else { return false }; return now.statuses.isEmpty }
        window.close()
        // Opened again: read back.
        let (again, now) = try await s.open()
        #expect(now.rated == 1 && now.rejected == 1)
        again.close()
    }

    /// A rating kept from an earlier session is found and written whichever
    /// way the clips are opened, and never by another clip with the name.
    @Test(arguments: [true, false]) func anUnsavedRatingIsFoundThroughTheCardAndTheFolderItself(madeThroughCard: Bool) async throws {
        let s = try await Setup()
        defer { s.end() }
        let (first, shoot) = try await s.open(madeThroughCard ? nil : s.clip)
        let photo = shoot.index.photos[0], volume = try #require(shoot.volume)
        let location = shoot.sidecarLocation(of: photo.photo, on: volume)
        first.close()
        try PendingScoresJournal(url: s.journalURL).record(SidecarIntent(rating: .some("4")), at: location, photo: WindowModel.check(photo), baseline: .empty)
        // The next launch.
        s.app = s.newApp()
        let (window, now) = try await s.open(madeThroughCard ? s.clip : nil)
        #expect(now.strayChanges.isEmpty && now.unidentifiedChanges.isEmpty)
        try await until("written") { self.rating(s.clip.appending(path: "C0001.xmp")) == "4" }
        try await until("shown") { guard case .shoot(let n) = window.screen else { return false }; return n.score(now.index.photos[0].id).rating.stars == 4 }
        window.close()
    }

    @Test func anUnsavedRatingOfAnotherClipIsNeverWritten() async throws {
        let s = try await Setup()
        defer { s.end() }
        let (first, shoot) = try await s.open()
        let photo = shoot.index.photos[0]
        let location = shoot.sidecarLocation(of: photo.photo, on: try #require(shoot.volume))
        first.close()
        // Same name, time and size: only the clip's own ID tells them apart.
        var check = WindowModel.check(photo)
        #expect(check.clipID != nil)
        check.clipID = "another"
        try PendingScoresJournal(url: s.journalURL).record(SidecarIntent(rating: .some("4")), at: location, photo: check, baseline: .empty)
        s.app = s.newApp()
        let (window, _) = try await s.open()
        try await until("left for the user") { guard case .shoot(let now) = window.screen else { return false }; return now.strayChanges.count == 1 }
        #expect(window.scoringBlocked(photo.id) == WindowModel.earlierChangeBlocks)
        await s.app.queue.idle()
        #expect(!FileManager.default.fileExists(atPath: s.clip.appending(path: "C0001.xmp").path))
        window.close()
    }

    /// Rated here, closed, changed in another app, opened again: the other
    /// app's score shows, and the next change is made over it.
    @Test func aChangeMadeElsewhereShowsOnReopening() async throws {
        let s = try await Setup()
        defer { s.end() }
        let (first, shoot) = try await s.open()
        let id = shoot.index.photos[0].id, xmp = s.clip.appending(path: "C0001.xmp")
        #expect(await first.score(.setRating(Rating(2)!), photo: id))
        await s.app.queue.idle()
        first.close()
        let text = try String(contentsOf: xmp, encoding: .utf8)
        try Data(text.replacing("Rating=\"2\"", with: "Rating=\"5\"").replacing("Rating>2<", with: "Rating>5<").utf8).write(to: xmp)
        try #require(rating(xmp) == "5")
        let (window, _) = try await s.open()
        try await until("the other app's score") { window.currentScore(id).rating.stars == 5 }
        #expect(await window.score(.setRating(Rating(1)!), photo: id))
        await s.app.queue.idle()
        #expect(rating(xmp) == "1")
        window.close()
    }

    /// The card's folder in one window and its CLIP in another would write
    /// the same sidecars: the second is refused, in either order.
    @Test(arguments: [true, false]) func theCardAndItsClipFolderCantBothBeOpen(cardFirst: Bool) async throws {
        let s = try await Setup()
        defer { s.end() }
        let (first, _) = try await s.open(cardFirst ? s.root : s.clip)
        let second = WindowModel(app: s.app)
        await second.openVideos(cardFirst ? s.clip : s.root)
        guard case .start(let message?) = second.screen else {
            Issue.record("opened: \(second.screen)")
            return
        }
        #expect(message.contains("open in another window"))
        #expect(s.app.holder(of: s.clip) === first)
        if !cardFirst { #expect(s.app.holder(of: s.root) == nil, "the refused window let go of its claim") }
        first.close()
        await second.openVideos(cardFirst ? s.clip : s.root)
        guard case .shoot = second.screen else {
            Issue.record("still refused: \(second.screen)")
            return
        }
        second.close()
        #expect(s.app.holder(of: s.clip) == nil && s.app.holder(of: s.root) == nil)
    }

    /// The write queue holds the picked folder's access for a sidecar inside it.
    @Test func savesUseThePickedFoldersAccess() async throws {
        let s = try await Setup()
        defer { s.end() }
        let (window, _) = try await s.open()
        #expect(s.app.access.root(of: s.clip) == s.root)
        window.close()
        #expect(s.app.access.root(of: s.clip) == s.root, "a save can still be under way")
        let (direct, _) = try await s.open(s.clip)
        #expect(s.app.access.root(of: s.clip) == s.clip)
        direct.close()
    }

    /// The open shoot's clips aren't listed as unsaved elsewhere.
    @Test func anOpenShootsClipsArentElsewhere() async throws {
        let s = try await Setup()
        defer { s.end() }
        let (window, shoot) = try await s.open()
        let photo = shoot.index.photos[0], volume = try #require(shoot.volume)
        window.handle(SidecarWriteQueue.Event(location: shoot.sidecarLocation(of: photo.photo, on: volume),
                                              status: .pending(intended: SidecarFields(rating: "3")), pending: SidecarIntent(rating: .some("3")), baseline: .empty))
        #expect(window.currentScore(photo.id).rating.stars == 3 && window.unsavedElsewhere.isEmpty)
        window.close()
    }

    /// The same by another path (here a symbolic link), in either order.
    @Test(arguments: [true, false]) func norByAnotherPath(cardFirst: Bool) async throws {
        let s = try await Setup()
        let link = FileManager.default.temporaryDirectory.appending(path: "VideoRatingTests-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: s.clip)
        defer { s.end(); try? FileManager.default.removeItem(at: link) }
        let (first, _) = try await s.open(cardFirst ? s.root : link)
        let second = WindowModel(app: s.app)
        await second.openVideos(cardFirst ? link : s.root)
        guard case .start(let message?) = second.screen else {
            Issue.record("opened: \(second.screen)")
            return
        }
        #expect(message.contains("open in another window"))
        #expect(s.app.holder(of: cardFirst ? link : s.root) == nil)
        first.close()
    }

    /// A folder with photos and clips: a clip's unsaved rating is left alone
    /// when it's opened for its photos, and written when for its videos.
    @Test func openingForPhotosLeavesAClipsUnsavedRatingAlone() async throws {
        let s = try await Setup(.merged)
        defer { s.end() }
        try FileManager.default.copyItem(at: s.root.appending(path: "C0001T01.JPG"), to: s.root.appending(path: "DSC00001.JPG"))
        let (first, shoot) = try await s.open()
        let clip = try #require(shoot.index.photos.first { $0.photo.stem == "C0001" })
        let location = shoot.sidecarLocation(of: clip.photo, on: try #require(shoot.volume))
        first.close()
        try PendingScoresJournal(url: s.journalURL).record(SidecarIntent(rating: .some("4")), at: location, photo: WindowModel.check(clip), baseline: .empty)
        s.app = s.newApp()
        let photos = WindowModel(app: s.app)
        await photos.open(s.root)
        guard case .shoot(let now) = photos.screen else {
            Issue.record("not open: \(photos.screen)")
            return
        }
        #expect(now.index.photos.map(\.photo.stem) == ["DSC00001"])
        #expect(now.strayChanges.isEmpty && now.unidentifiedChanges.isEmpty)
        #expect(photos.unsavedElsewhere.map(\.earlier.count) == [1], "still listed for the user")
        photos.close()
        let (window, _) = try await s.open()
        try await until("written") { self.rating(s.root.appending(path: "C0001.xmp")) == "4" }
        window.close()
    }

    /// The same while the write still waits in this session: it's listed as
    /// elsewhere, never as one of the photos'.
    @Test func aClipsWaitingSaveIsntOneOfThePhotos() async throws {
        let s = try await Setup(.merged)
        defer { s.end() }
        try FileManager.default.copyItem(at: s.root.appending(path: "C0001T01.JPG"), to: s.root.appending(path: "DSC00001.JPG"))
        let photos = WindowModel(app: s.app)
        await photos.open(s.root)
        guard case .shoot(let shoot) = photos.screen, let volume = shoot.volume else {
            Issue.record("not open: \(photos.screen)")
            return
        }
        let clip = SidecarLocation(folder: s.root, volume: volume, stem: "C0001")
        #expect(shoot.photoID(at: clip) == nil && shoot.photoID(at: SidecarLocation(folder: s.root, volume: volume, stem: "DSC00001")) != nil)
        photos.handle(SidecarWriteQueue.Event(location: clip, status: .failed(.wrongVolume, intended: SidecarFields(rating: "3")),
                                              pending: SidecarIntent(rating: .some("3")), baseline: .empty))
        guard case .shoot(let now) = photos.screen else { return }
        #expect(now.statuses.isEmpty && now.problems == 0)
        photos.close()
    }
}
