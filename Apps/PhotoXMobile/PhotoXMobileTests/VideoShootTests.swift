import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// Labs → Open Videos: small playable clips made for the test, as a card's
/// folders or side by side.
@MainActor struct VideoShootTests {
    func window() -> WindowModel {
        let dir = FileManager.default.temporaryDirectory
        return WindowModel(app: AppModel(journalURL: dir.appending(path: "videos-\(UUID().uuidString).log"), labsURL: nil, cardTestURL: nil, serversURL: nil))
    }

    func open(_ layout: TestClips.Layout, count: Int = 2) async throws -> (WindowModel, WindowModel.Shoot, URL) {
        let url = try await TestClips.makeFolder(count: count, layout: layout, folderName: "VideoShootTests-\(UUID().uuidString)")
        let window = window()
        await window.openVideos(url)
        guard case .shoot(let shoot) = window.screen else {
            Issue.record("not open: \(window.screen)")
            throw CancellationError()
        }
        return (window, shoot, url)
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(20) else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test(arguments: [TestClips.Layout.m4root, .merged]) func opensWithLengthsThumbnailsAndProxies(layout: TestClips.Layout) async throws {
        let (window, shoot, url) = try await open(layout)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        #expect(shoot.index.photos.map(\.photo.stem) == ["C0001", "C0002"] && shoot.clips == 2)
        #expect(abs(shoot.clipSeconds - 3) < 0.1)
        #expect(shoot.subfolders == [layout == .m4root ? "CLIP" : ""])
        #expect(shoot.index.photos.map { $0.photo.clip?.proxy != nil } == [false, true])
        for photo in shoot.index.photos {
            #expect(window.thumbnails.image(for: photo) != nil && photo.problem == nil)
        }
        #expect(shoot.index.otherFiles == 0)
    }

    /// No camera thumbnail: the grid and the viewer take a frame of the clip.
    @Test func aClipWithoutAThumbnailGetsAFrameOfItsOwn() async throws {
        let (window, shoot, url) = try await open(.bare)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        let photo = shoot.index.photos[0]
        #expect(window.thumbnails.image(for: photo) == nil, "not yet")
        try await until { window.thumbnails.image(for: photo) != nil }
        window.openViewer(at: photo.id, screenPixels: 1000)
        let viewer = try #require(window.viewer)
        try await until { viewer.image != nil }
        #expect(viewer.problem == nil && !viewer.hasRAW)
    }

    @Test func theViewerShowsAClipsPictureAndCountsZoomInTheFullVideo() async throws {
        let (window, shoot, url) = try await open(.m4root)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        window.openViewer(at: shoot.index.photos[1].id, screenPixels: 1000)
        let viewer = try #require(window.viewer)
        try await until { viewer.image != nil }
        #expect(viewer.photoWidth == 640, "the full video's width, not the thumbnail's or the proxy's")
    }

    @Test func clipsArentRatedOrExportedYet() async throws {
        let (window, shoot, url) = try await open(.m4root)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        let id = shoot.index.photos[0].id
        #expect(window.scoringBlocked(id) == "Videos can’t be rated yet.")
        #expect(await window.score(.rejectTap, photo: id) == false)
        #expect(!FileManager.default.fileExists(atPath: url.appending(path: "CLIP/C0001.xmp").path))
        window.openExport()
        #expect(window.export == nil)
    }

    @Test func aFolderWithoutClipsSaysWhatToOpen() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "VideoShootTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("x".utf8).write(to: url.appending(path: "DSC00001.HIF"))
        let window = window()
        await window.openVideos(url)
        #expect(window.screen == .start(message: WindowModel.noClipsMessage(url.lastPathComponent)))
    }

    /// From an open shoot: that one closes, then the videos open.
    @Test func replacesTheOpenShoot() async throws {
        let (window, _, url) = try await open(.merged, count: 1)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        let other = try await TestClips.makeFolder(count: 1, layout: .m4root, folderName: "VideoShootTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: other) }
        guard case .shoot(let shoot) = window.screen else { return }
        window.openViewer(at: shoot.index.photos[0].id, screenPixels: 500)
        await window.openVideos(other)
        #expect(window.openFolder == other && window.viewer == nil)
    }

    @Test func words() {
        #expect([0.4, 7.2, 65, 3723].map(ClipText.length) == ["0:01", "0:07", "1:05", "1:02:03"])
        #expect(ClipText.count(photos: 0, clips: 7, seconds: 150) == "7 clips · 2:30")
        #expect(ClipText.count(photos: 1, clips: 1, seconds: 5) == "1 photo · 1 clip · 0:05")
        #expect(ClipText.count(photos: 12, clips: 0, seconds: 0) == "12 photos")
        let clip = ClipInfo(duration: 1, frameRate: 24_000 / 1001, captureFrameRate: 120_000 / 1001, pixelSize: PixelSize(width: 3840, height: 2160),
                            codec: "hvc1", bitDepth: 10, chroma: 422, sound: "twos", gamma: "s-log3-cine")
        #expect(ClipText.format(clip) == "4K · 23.98p" && ClipText.slow(clip) == "5× slow" && ClipText.codec(clip) == "HEVC 4:2:2 10-bit")
        #expect(ClipText.gamma(clip) == "S-Log3" && ClipText.sound(clip) == "Uncompressed sound")
        #expect(ClipText.distance(0.762) == "0.76 m" && ClipText.distance(14.83) == "14.8 m" && ClipText.distance(.infinity) == "∞")
    }
}
