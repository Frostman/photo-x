import AVFoundation
import Foundation
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// Playing a clip, on small ones made for the test (30 pictures a second).
@MainActor @Suite(.serialized) struct ClipPlayerTests {
    /// The second of two clips, 2 s long with a proxy, in a shoot that's open.
    func open(count: Int = 2) async throws -> (WindowModel, ViewerModel, URL) {
        let url = try await TestClips.makeFolder(count: count, layout: .m4root, folderName: "ClipPlayerTests-\(UUID().uuidString)")
        let journal = FileManager.default.temporaryDirectory.appending(path: "clips-\(UUID().uuidString).log")
        let window = WindowModel(app: AppModel(journalURL: journal, labsURL: nil, cardTestURL: nil, serversURL: nil))
        await window.openVideos(url)
        guard case .shoot(let shoot) = window.screen else { throw CancellationError() }
        window.openViewer(at: shoot.index.photos[1].id, screenPixels: 800)
        return (window, try #require(window.viewer), url)
    }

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

    func end(_ window: WindowModel, _ url: URL) {
        window.close()
        try? FileManager.default.removeItem(at: url)
    }

    @Test func playsByItselfMutedFromTheProxyAndLoops() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        #expect(viewer.clipPlayer == nil, "not before it has stayed on screen")
        try await until("a player") { viewer.clipPlayer != nil }
        let player = try #require(viewer.clipPlayer)
        #expect(player.hasProxy && !player.showsFull && player.isMuted)
        try await until("it plays") { player.isPlaying && player.position > 1.2 }
        try await until("it starts over") { player.position < 0.8 }
        #expect(player.isPlaying && player.problem == nil)
        player.pause()
        let stopped = player.position
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(player.position - stopped) < 0.1)
    }

    @Test func waitsForPlayWhenSet() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url); window.settings.autoplayClips = true }
        window.settings.autoplayClips = false
        viewer.go(by: -1)
        try await until("a player") { viewer.clipPlayer != nil }
        #expect(viewer.clipPlayer?.isPlaying == false)
        #expect(viewer.clipPlayer?.hasProxy == false && viewer.clipPlayer?.showsFull == true, "no proxy: the full video")
    }

    /// Exact to the picture, the newest place asked for wins, and playing
    /// goes on after a scrub only if it was playing.
    @Test func scrubsAndStepsToTheExactPicture() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.1 }
        let player = try #require(viewer.clipPlayer)
        let video = try #require(player.layers.first?.player)
        func shows(_ seconds: Double) -> Bool { abs(video.currentTime().seconds - seconds) < 0.002 }
        player.beginScrub()
        for i in 1 ... 40 { player.seek(to: Double(i) * 0.04) }
        #expect(player.position == 1.6 && player.isScrubbing)
        try await until("the last place") { shows(1.6) }
        player.endScrub()
        try await until("it plays on") { player.position > 1.65 || player.position < 1 }
        player.pause()
        #expect(abs(player.position - video.currentTime().seconds) < 0.001, "where it stopped, not the last tick")
        player.seek(to: 1)
        try await until("1 s") { shows(1) }
        player.step(1)
        #expect(!player.isPlaying)
        try await until("the next picture") { shows(31.5 / 30) }
        player.step(1)
        player.step(-1)
        player.step(-1)
        try await until("one before") { shows(30.5 / 30) }
        player.skip(-10)
        try await until("the start") { shows(0) }
        player.skip(100)
        #expect(player.position < player.duration, "never past the last picture")
    }

    /// The RAW switch: the full video at the same moment, and back.
    @Test(arguments: [true, false]) func theRAWSwitchKeepsThePlace(playing: Bool) async throws {
        let (window, viewer, url) = try await open(count: 6)
        defer { end(window, url) }
        viewer.go(by: 4)   // the sixth: 6 s, with a proxy
        try await until("a player") { viewer.clipPlayer?.hasProxy == true && viewer.clipPlayer!.duration > 5 }
        let player = try #require(viewer.clipPlayer)
        if !playing {
            player.pause()
            player.seek(to: 2)
        }
        try await until("under way") { player.position > 0.2 }
        for full in [true, false] {
            let old = player.layers.first
            player.toggleFull()
            #expect(player.wantsFull == full && player.showsFull != full, "the other stays until it's ready")
            try await until("switched") { player.showsFull == full }
            #expect(player.layers.count == 1 && player.layers.first !== old && player.layers.first?.isReadyForDisplay == true)
            #expect(player.isPlaying == playing && player.fullProblem == nil)
            if !playing { #expect(abs((player.layers.first?.player?.currentTime().seconds ?? 0) - 2) < 0.002) }
        }
        if playing { try await until("it goes on") { player.position > 1 } }
    }

    @Test func switchingBackBeforeItsReadyChangesNothing() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("a player") { viewer.clipPlayer != nil }
        let player = try #require(viewer.clipPlayer)
        let before = player.layers.first
        player.toggleFull()
        player.toggleFull()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!player.showsFull && !player.wantsFull && player.layers.count == 1 && player.layers.first === before)
    }

    @Test func aBrokenFullVideoLeavesTheProxyPlaying() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.05 }
        try Data("broken".utf8).write(to: url.appending(path: "CLIP/C0002.MP4"))
        let player = try #require(viewer.clipPlayer)
        player.toggleFull()
        try await until("it says why") { player.fullProblem != nil }
        #expect(!player.wantsFull && !player.showsFull && player.isPlaying && player.problem == nil && player.layers.count == 1)
    }

    /// Leaving a clip, or the viewer, lets its file go; the next starts anew.
    @Test func leavingEndsIt() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("a player") { viewer.clipPlayer != nil }
        let first = try #require(viewer.clipPlayer)
        viewer.go(by: -1)
        #expect(viewer.clipPlayer == nil && first.layers.isEmpty && !first.isPlaying)
        try await until("the next") { viewer.clipPlayer != nil }
        let second = try #require(viewer.clipPlayer)
        window.closeViewer(at: viewer.current.id)
        #expect(second.layers.isEmpty && viewer.clipPlayer == nil)
    }

    /// Passed by quickly, a clip is never opened.
    @Test func aClipPassedByIsNeverOpened() async throws {
        let (window, viewer, url) = try await open(count: 4)
        defer { end(window, url) }
        for step in [1, 1, -1, -1, 1] {
            viewer.go(by: step)
            #expect(viewer.clipPlayer == nil)
        }
        try await until("the last one") { viewer.clipPlayer != nil }
    }

    @Test func times() {
        #expect(ClipBar.exact(24.319) == "0:24.31" && ClipBar.exact(0) == "0:00.00" && ClipBar.exact(3725.5) == "1:02:05.50")
    }

    /// Paused on the last picture, the RAW switch still finishes, there.
    @Test func theRAWSwitchOnTheLastPicture() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.05 }
        let player = try #require(viewer.clipPlayer)
        player.pause()
        player.seek(to: 100)
        let last = player.position
        try await until("there") { abs((player.layers.first?.player?.currentTime().seconds ?? 0) - last) < 0.002 }
        player.toggleFull()
        try await until("switched") { player.showsFull }
        #expect(!player.isPlaying && abs((player.layers.first?.player?.currentTime().seconds ?? 0) - last) < 0.04)
    }

    /// A pause or a skip while the full video gets ready holds.
    @Test(arguments: [true, false]) func whatsDoneDuringTheSwitchHolds(pause: Bool) async throws {
        let (window, viewer, url) = try await open(count: 6)
        defer { end(window, url) }
        viewer.go(by: 4)
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.2 && viewer.clipPlayer!.duration > 5 }
        let player = try #require(viewer.clipPlayer)
        player.toggleFull()
        try await Task.sleep(for: .milliseconds(250))
        if pause { player.pause() } else { player.seek(to: 4) }
        let place = player.position
        try await until("switched") { player.showsFull }
        #expect(player.isPlaying == !pause)
        let now = player.layers.first?.player?.currentTime().seconds ?? 0
        #expect(pause ? abs(now - place) < 0.04 : now >= 3.9, "at \(now), was \(place)")
    }

    /// Quick taps and drags never leave it stopped while it should play.
    @Test func quickPausesAndScrubsPlayOn() async throws {
        let (window, viewer, url) = try await open(count: 6)
        defer { end(window, url) }
        viewer.go(by: 4)
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.1 }
        let player = try #require(viewer.clipPlayer)
        for i in 1 ... 8 {
            player.toggle()
            player.toggle()
            player.beginScrub()
            player.seek(to: Double(i) * 0.4)
            player.endScrub()
            try await Task.sleep(for: .milliseconds(i * 20))
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(player.isPlaying)
        let from = player.position
        try await until("it goes on") { player.position > from + 0.1 || player.position < from }
    }

    /// Stopped by the system (a call, headphones unplugged): the bar says so.
    @Test func stoppedFromOutsideShowsAsPaused() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("it plays") { viewer.clipPlayer?.isPlaying == true && viewer.clipPlayer!.position > 0.1 }
        let player = try #require(viewer.clipPlayer)
        player.layers.first?.player?.pause()
        try await until("paused") { !player.isPlaying }
        player.play()
        let from = player.position
        try await until("plays on") { player.position > from + 0.1 || player.position < from }
        #expect(player.isPlaying)
    }

    /// The sound session is on while any window's clip is heard, and stays
    /// from one clip to the next.
    @Test func theSoundSessionLastsAcrossClipsAndWindows() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        try await until("a player") { viewer.clipPlayer != nil }
        let one = try #require(viewer.clipPlayer)
        let clip = try #require(viewer.current.photo.clip)
        let other = ClipPlayer(clip, info: viewer.current.clip, in: url, muted: false)
        one.isMuted = false
        #expect(ClipSound.isOn)
        other.close()
        try await Task.sleep(for: .milliseconds(1300))
        #expect(ClipSound.isOn, "the first is still heard")
        one.isMuted = true
        #expect(ClipSound.isOn, "not at once")
        one.isMuted = false
        try await Task.sleep(for: .milliseconds(1300))
        #expect(ClipSound.isOn)
        one.isMuted = true
        try await until("off") { !ClipSound.isOn }
    }

    @Test func aLengthMissingFromTheIndexComesFromThePlayer() async throws {
        let (window, viewer, url) = try await open()
        defer { end(window, url) }
        var info = try #require(viewer.current.clip)
        info.duration = 0
        let player = ClipPlayer(try #require(viewer.current.photo.clip), info: info, in: url, muted: true)
        defer { player.close() }
        try await until("its length") { abs(player.duration - 2) < 0.1 }
    }

    @Test func numbersThatMakeNoSenseDontCrash() {
        #expect(ClipText.length(.infinity) == "0:00" || !ClipText.length(.infinity).isEmpty)
        #expect(!ClipText.length(9e18).isEmpty && !ClipBar.exact(9e18).isEmpty && ClipBar.exact(.nan) == "0:00.00")
        #expect(ClipText.clock(0) == "0:00" && ClipText.length(0.2) == "0:01")
    }
}
