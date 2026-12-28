import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The camera's focus frame while a clip plays, on the owner's own clips
/// (read-only): made-up clips have no camera data.
@MainActor @Suite(.serialized) struct ClipFocusTests {
    nonisolated static let sample = RawViewerTests.sample.appending(path: "M4ROOT")
    nonisolated static let hasSample = FileManager.default.fileExists(atPath: sample.appending(path: "CLIP/C0026.MP4").path)

    func until(_ what: String, _ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(15) else {
                Issue.record("never: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(.enabled(if: hasSample, "needs the local sample/ clips")) func followsThePictureAndCanBeOff() async throws {
        let photo = try #require(try await Indexer.index(Self.sample, using: LocalFileSystem(), clips: true).photos.first { $0.photo.stem == "C0026" })
        let player = ClipPlayer(try #require(photo.photo.clip), info: photo.clip, in: Self.sample, muted: true)
        defer { player.close() }
        var drawn: [Bool] = []
        player.onFocus = { drawn.append($0?.focusFrame != nil) }
        #expect(player.focus == nil, "off until asked for")
        player.wantsFocus = true
        try await until("a frame, paused at the start") { player.focus?.focusFrame != nil }
        let first = try #require(player.focus?.focusFrame)
        #expect(first.x >= 0 && first.y >= 0 && first.x + first.width <= 1 && first.y + first.height <= 1)
        #expect(first.width > 0 && first.width < 0.9)
        // Another place: its own second is read, and nothing old is shown meanwhile.
        player.seek(to: player.duration * 0.7)
        #expect(player.focus == nil)
        try await until("a frame there") { player.focus?.focusFrame != nil }
        player.wantsFocus = false
        #expect(player.focus == nil && drawn.last == false)
    }

    @Test func aClipWithoutCameraDataHasNone() async throws {
        let url = try await TestClips.makeFolder(count: 1, layout: .bare, folderName: "ClipFocusTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let focus = ClipFocus(url.appending(path: "C0001.MP4"), using: LocalFileSystem())
        for _ in 0 ..< 20 {
            #expect(focus.overlay(at: 0) == nil)
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
