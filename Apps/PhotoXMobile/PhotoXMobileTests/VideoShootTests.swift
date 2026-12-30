import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// Folders of videos: small playable clips made for the test, as a card's
/// folders or side by side.
@MainActor struct VideoShootTests {
    func window() -> WindowModel {
        let dir = FileManager.default.temporaryDirectory
        return WindowModel(app: AppModel(journalURL: dir.appending(path: "videos-\(UUID().uuidString).log"), labsURL: nil, cardTestURL: nil, serversURL: nil))
    }

    func open(_ layout: TestClips.Layout, count: Int = 2) async throws -> (WindowModel, WindowModel.Shoot, URL) {
        let url = try await TestClips.makeFolder(count: count, layout: layout, folderName: "VideoShootTests-\(UUID().uuidString)")
        let window = window()
        await window.open(url)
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

    /// Export from `M4ROOT`: every file of every clip into one folder; not
    /// into the card, and Photos isn't offered.
    @Test func clipsAreExportedWithAllTheirFiles() async throws {
        let (window, shoot, url) = try await open(.m4root)
        let target = FileManager.default.temporaryDirectory.appending(path: "VideoShootTests-target-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { window.close(); try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: target) }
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
        #expect(await window.score(.setRating(Rating(4)!), photo: shoot.index.photos[1].id))
        await window.app.queue.idle()
        window.openExport()
        let export = try #require(window.export)
        #expect(export.noun == .clip && export.hasClips)
        export.choose(url.appending(path: "CLIP"))
        try await until("refused") { !export.scanning }
        #expect(export.sameFolder && export.blocked == "Choose another folder.")
        export.choose(target)
        try await until("read") { export.blocked == nil }
        export.start(.skip)
        try await until("done") { export.isDone }
        guard case .copied(let outcome) = export.run else {
            Issue.record("\(export.run)")
            return
        }
        #expect(outcome.failure == nil && outcome.leftOut.isEmpty)
        var expected: Set<String> = []
        for folder in ["CLIP", "SUB", "THMBNL"] {
            for file in try FileManager.default.contentsOfDirectory(at: url.appending(path: folder), includingPropertiesForKeys: nil) {
                expected.insert(file.lastPathComponent)
                #expect(try Data(contentsOf: file) == Data(contentsOf: target.appending(path: file.lastPathComponent)), "\(file.lastPathComponent)")
            }
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: target.path)) == expected && expected.contains("C0002.xmp") && expected.contains("C0002S03.MP4"))
        guard case .done(let report)? = outcome.check else {
            Issue.record("not checked: \(String(describing: outcome.check))")
            return
        }
        #expect(report.checked == expected.count && report.problems.isEmpty)
        // Again: it's all there.
        export.review()
        try await until("read again") { export.allThere == .yes }
        window.closeExport()
    }

    @Test func anEmptyFolderSaysSo() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "VideoShootTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let window = window()
        await window.open(url)
        #expect(window.screen == .start(message: "No photos or videos found in \(url.lastPathComponent)."))
    }

    /// Another folder opened from an open shoot takes its place.
    @Test func replacesTheOpenShoot() async throws {
        let (window, _, url) = try await open(.merged, count: 1)
        defer { window.close(); try? FileManager.default.removeItem(at: url) }
        let other = try await TestClips.makeFolder(count: 1, layout: .m4root, folderName: "VideoShootTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: other) }
        guard case .shoot(let shoot) = window.screen else { return }
        window.openViewer(at: shoot.index.photos[0].id, screenPixels: 500)
        await window.open(other)
        #expect(window.openFolder == other && window.viewer == nil)
    }

    @Test func words() {
        #expect([0.4, 7.2, 65, 3723].map(ClipText.length) == ["0:01", "0:07", "1:05", "1:02:03"])
        #expect([(12, 0), (0, 1), (1, 7)].map { ClipText.count(photos: $0.0, clips: $0.1) } == ["12 photos", "1 video", "1 photo · 7 videos"])
        #expect(ClipText.count(photos: 5, clips: 1, ofPhotos: 300, clips: 7) == "5 of 300 photos, 1 of 7 videos")
        #expect(ClipText.count(photos: 0, clips: 1, ofPhotos: 1, clips: 1) == "0 of 1 photo, 1 of 1 video")
        #expect(ClipText.shown(photos: 9, clips: 0, ofPhotos: 9, clips: 0) == "9 of 9 photos" && ClipText.shown(photos: 0, clips: 2, ofPhotos: 0, clips: 2) == "2 of 2 videos")
        #expect(ClipText.count(photos: 5, clips: 0, ofPhotos: 9, clips: 0) == "5 of 9 photos" && ClipText.count(photos: 9, clips: 0, ofPhotos: 9, clips: 0) == "9 photos")
        let clip = ClipInfo(duration: 1, frameRate: 24_000 / 1001, captureFrameRate: 120_000 / 1001, pixelSize: PixelSize(width: 3840, height: 2160),
                            codec: "hvc1", bitDepth: 10, chroma: 422, sound: "twos", gamma: "s-log3-cine")
        #expect(ClipText.format(clip) == "4K · 23.98p" && ClipText.slow(clip) == "5× slow" && ClipText.codec(clip) == "HEVC 4:2:2 10-bit")
        #expect(ClipText.gamma(clip) == "S-Log3" && ClipText.sound(clip) == "Uncompressed sound")
        #expect(ClipText.distance(0.762) == "0.76 m" && ClipText.distance(14.83) == "14.8 m" && ClipText.distance(.infinity) == "∞")
    }
}
