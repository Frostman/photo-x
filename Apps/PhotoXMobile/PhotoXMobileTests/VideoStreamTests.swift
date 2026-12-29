import AVFoundation
import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXMetadata
import PhotoXModel
import PhotoXOverlay
import Synchronization
import Testing
@testable import PhotoXMobile

/// Files under `root` at URLs AVFoundation can't read, as a saved server's
/// are: slow, failing for a while or for good, and counted.
final class FarFileSystem: FileSystem {
    static let folder = URL(string: "photox-far://clips/")!
    struct State {
        var reads = 0
        var bytes: Int64 = 0
        /// Reads that aren't whole blocks of the stream.
        var other = 0
        var most = 0, now = 0
        /// Reads of MP4s fail with this, all or those that begin in `where`.
        var failing: Int32?
        var range: Range<Int64> = 0 ..< .max
        /// MP4s end here.
        var end = Int64.max
        var delay = 0.0
    }

    let root: URL
    let delay: Double
    let state = Mutex(State())
    private let base = LocalFileSystem()

    init(_ root: URL, delay: Double = 0.002) {
        self.root = root
        self.delay = delay
    }

    private func local(_ url: URL) -> URL {
        url.path.split(separator: "/").reduce(root) { $0.appending(path: String($1)) }
    }

    func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: local(folder)) }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: local(file)) }
    func isFolder(_ url: URL) -> Bool { base.isFolder(local(url)) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
        let (failing, end, more) = state.withLock { s in
            s.reads += 1
            if length != 1 << 20, length != 256 << 10 { s.other += 1 }
            s.now += 1
            s.most = max(s.most, s.now)
            return (s.range.contains(offset) ? s.failing : nil, s.end, s.delay)
        }
        defer { state.withLock { $0.now -= 1 } }
        Thread.sleep(forTimeInterval: delay + more)
        if let failing, file.pathExtension == "MP4" { throw FileSystemError(.read, name: file.lastPathComponent, code: failing) }
        let left = file.pathExtension == "MP4" ? Int(max(0, min(end - offset, Int64(length)))) : length
        let data = left == 0 ? Data() : try base.read(local(file), offset: offset, length: left)
        state.withLock { $0.bytes += Int64(data.count) }
        return data
    }
}

/// Playing clips AVFoundation can't read by itself.
@MainActor @Suite(.serialized) struct VideoStreamTests {
    func until(_ what: String, within limit: Duration = .seconds(20), _ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < limit else {
                Issue.record("never: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func clips(_ count: Int = 6) async throws -> (FarFileSystem, [IndexedPhoto]) {
        let root = try await TestClips.makeFolder(count: count, layout: .m4root, folderName: "VideoStreamTests-\(UUID().uuidString)")
        let fs = FarFileSystem(root)
        return (fs, try await Indexer.index(FarFileSystem.folder, using: fs, clips: true).photos)
    }

    func player(_ photo: IndexedPhoto, _ fs: any FileSystem, _ tuning: VideoStream.Tuning? = nil) throws -> ClipPlayer {
        ClipPlayer(try #require(photo.photo.clip), info: photo.clip, in: FarFileSystem.folder, muted: true, fs: fs, tuning: tuning)
    }

    /// The proxy plays, seeks land on the picture, the RAW switch changes
    /// to the full video and back, and it loops.
    @Test func playsSeeksAndSwitches() async throws {
        let (fs, photos) = try await clips()
        defer { try? FileManager.default.removeItem(at: fs.root) }
        let player = try player(photos[5], fs)
        defer { player.close() }
        player.play()
        try await until("it plays") { player.position > 0.3 && player.isPlaying }
        player.pause()
        player.seek(to: 4)
        try await until("4 s") { abs((player.layers.first?.player?.currentTime().seconds ?? 0) - 4) < 0.002 }
        player.play()
        for full in [true, false] {
            player.toggleFull()
            try await until("full: \(full)") { player.showsFull == full }
        }
        player.seek(to: 5.5)
        try await until("it starts over") { player.position < 1 }
        #expect(player.isPlaying && player.problem == nil && player.fullProblem == nil)
        #expect(fs.state.withLock { $0.most } <= VideoStream.lanes * 2, "two versions at most, two reads each")
    }

    /// The connection is gone for two seconds: it waits, then plays by itself.
    @Test func aConnectionThatComesBack() async throws {
        let (fs, photos) = try await clips(2)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        fs.state.withLock { $0.failing = ETIMEDOUT }
        let player = try player(photos[1], fs)
        defer { player.close() }
        player.play()
        try await Task.sleep(for: .seconds(2))
        #expect(player.problem == nil && player.isPlaying)
        fs.state.withLock { $0.failing = nil }
        try await until("it plays") { player.position > 0.2 }
        #expect(!player.isWaiting)
    }

    /// A file that's gone, or a refused sign-in: said at once, in words.
    @Test(arguments: [(ENOENT, "isn’t there any more"), (EAUTH, "sign in")]) func whatWontComeBackIsSaid(code: Int32, words: String) async throws {
        let (fs, photos) = try await clips(2)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        fs.state.withLock { $0.failing = code }
        let player = try player(photos[1], fs)
        defer { player.close() }
        player.play()
        try await until("why", within: .seconds(5)) { player.problem != nil }
        #expect(player.problem?.contains(words) == true && !player.isPlaying)
        // Asked for once by each read, not over and over, also when the
        // user drags the bar then.
        player.seek(to: 1)
        try await Task.sleep(for: .milliseconds(500))
        let reads = fs.state.withLock { $0.reads }
        try await Task.sleep(for: .milliseconds(2500))
        #expect(fs.state.withLock { $0.reads } - reads < 5)
    }

    /// Given far too little ahead, it still plays to the end: what it waits
    /// for comes, whatever the guess of where it is.
    @Test func aPlayerThatWaitsGetsMore() async throws {
        let (fs, photos) = try await clips(6)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        let size = try #require(photos[4].photo.clip?.main.fingerprint.size)
        let tuning = VideoStream.Tuning(block: 2048, seconds: 0.05, least: 2048, most: 4096)
        #expect(size > 5 * tuning.most, "\(size)")
        let player = try player(photos[4], fs, tuning)
        defer { player.close() }
        player.play()
        try await until("past 2 s", within: .seconds(40)) { player.position > 2 }
        #expect(player.problem == nil)
    }

    /// A part ahead can't be read while an earlier one is still on its way:
    /// said, without asking for it again and again meanwhile.
    @Test func aPartThatsGoneIsAskedForOnce() async throws {
        let (fs, photos) = try await clips(6)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        fs.state.withLock { s in
            s.failing = ENOENT
            s.range = 8192 ..< 16384
            s.delay = 0.1
        }
        let before = fs.state.withLock { $0.reads }
        let player = try player(photos[4], fs, VideoStream.Tuning(block: 1024))
        defer { player.close() }
        player.play()
        try await until("why") { player.problem != nil }
        #expect(fs.state.withLock { $0.reads } - before < 100, "\(fs.state.withLock { $0.reads } - before)")
    }

    /// The file is shorter than it was when the folder was opened.
    @Test func aFileThatGotShorter() async throws {
        let (fs, photos) = try await clips(2)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        fs.state.withLock { $0.end = 3000 }
        let player = try player(photos[1], fs)
        defer { player.close() }
        player.play()
        try await until("why") { player.problem != nil }
        #expect(player.problem?.contains("changed on the server") == true, "\(player.problem ?? "")")
    }

    /// The full video comes too slowly to catch up with the proxy: that
    /// stands still on its picture until it's there, and nothing jumps back.
    @Test(arguments: [false, true]) func aSlowSwitchNeverJumpsBack(pausedMeanwhile: Bool) async throws {
        let (fs, photos) = try await clips(6)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        let player = try player(photos[5], fs)
        defer { player.close() }
        player.play()
        try await until("it plays") { player.position > 0.3 }
        fs.state.withLock { $0.delay = 1.6 }
        player.toggleFull()
        var last = player.position
        if pausedMeanwhile {
            // Pause, play and a scrub while it stands still change nothing.
            try await until("it's held", within: .seconds(40)) { player.holding || player.showsFull }
            player.pause()
            player.play()
            player.beginScrub()
            player.seek(to: 2)
            player.endScrub()
            last = 2
        }
        try await until("the full video", within: .seconds(40)) {
            // It may start over at the end, never anything else.
            #expect(player.position >= last - 0.1 || player.position < 0.6, "from \(last) to \(player.position)")
            last = player.position
            return player.showsFull
        }
        #expect(player.position >= last - 0.1 || player.position < 0.6)
        #expect(player.isPlaying)
        fs.state.withLock { $0.delay = 0 }
        try await until("it goes on") { player.position > last + 0.1 || player.position < last }
    }

    /// Closed: nothing is read any more.
    @Test func closingEndsTheReads() async throws {
        let (fs, photos) = try await clips(2)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        fs.state.withLock { $0.failing = ETIMEDOUT }
        let player = try player(photos[1], fs)
        player.play()
        try await until("it reads") { fs.state.withLock { $0.reads } > 0 }
        player.close()
        try await Task.sleep(for: .milliseconds(700))
        let reads = fs.state.withLock { $0.reads }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(fs.state.withLock { $0.reads } == reads)
    }

    /// AVFoundation can cancel its last request and wait for ever without
    /// another (seen under load): told after a second, less and less often
    /// while it lasts, and not when nothing is needed.
    @Test func aPlayerThatAsksForNothingIsNoticed() async throws {
        let stream = VideoStream(FileSystemVideoBytes(URL(filePath: "/none"), using: LocalFileSystem()), size: 1000, tuning: .init(block: 100))
        defer { stream.close() }
        let told = Mutex(0)
        stream.onStarved = { told.withLock { $0 += 1 } }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(told.withLock { $0 } == 0, "nothing needed")
        stream.needed(true)
        try await Task.sleep(for: .milliseconds(700))
        #expect(told.withLock { $0 } == 0, "not at once")
        try await until("told", within: .seconds(5)) { told.withLock { $0 } == 2 }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(told.withLock { $0 } == 2, "it backs off")
        stream.needed(false)
        try await Task.sleep(for: .milliseconds(700))
        let before = told.withLock { $0 }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(told.withLock { $0 } == before)
    }

    /// A tile or viewer picture of a clip without the camera's thumbnail.
    @Test func aPictureOfItsOwn() async throws {
        let (fs, photos) = try await clips(2)
        defer { try? FileManager.default.removeItem(at: fs.root) }
        let image = try await ClipStill.make(try #require(photos[1].photo.clip), in: FarFileSystem.folder, maxPixelSize: 200, using: fs)
        #expect(max(image.width, image.height) == 200)
    }

    /// A clip of 870 MB: only what's near the playhead is read, not all of it.
    @Test(.enabled(if: ClipFocusTests.hasSample, "needs the local sample/ clips")) func aBigClipIsntReadWhole() async throws {
        let fs = FarFileSystem(ClipFocusTests.sample)
        let photo = try #require(try await Indexer.index(FarFileSystem.folder, using: fs, clips: true).photos.first { $0.photo.stem == "C0021" })
        #expect(photo.photo.clip?.proxy == nil)
        let before = fs.state.withLock { $0.bytes }
        let player = try player(photo, fs)
        defer { player.close() }
        player.pause()
        try await until("its first picture") { player.layers.first?.isReadyForDisplay == true }
        try await Task.sleep(for: .seconds(3))
        let paused = fs.state.withLock { $0.bytes } - before
        #expect(paused < 300 << 20, "\(paused >> 20) MB, paused at the start")
        player.seek(to: 20)
        try await until("20 s") { abs((player.layers.first?.player?.currentTime().seconds ?? 0) - 20) < 0.02 }
        #expect(player.problem == nil)
    }

    /// A real clip without a proxy, as from a server: its focus frame is
    /// drawn as it plays, each picture's own, for two reads a second (and
    /// two to open it).
    @Test(.enabled(if: ClipFocusTests.hasSample, "needs the local sample/ clips")) func theFocusFrameOfAFullVideo() async throws {
        let fs = FarFileSystem(ClipFocusTests.sample)
        let photo = try #require(try await Indexer.index(FarFileSystem.folder, using: fs, clips: true).photos.first { $0.photo.stem == "C0021" })
        let clip = try #require(photo.photo.clip)
        #expect(clip.proxy == nil)
        let direct = try #require(try ClipFocusReader(clip.main.url(in: ClipFocusTests.sample), using: LocalFileSystem()))
        let boxes = try direct.boxes(0 ..< 240, using: LocalFileSystem())
        let before = fs.state.withLock { $0.other }
        let player = try player(photo, fs)
        defer { player.close() }
        var drawn: [(at: Double, frame: AFOverlay?)] = []
        player.onFocus = { [weak player] in drawn.append((player?.position ?? 0, $0)) }
        player.wantsFocus = true
        player.play()
        try await until("three seconds") { player.position > 3 }
        player.pause()
        let playing = drawn.filter { $0.at > 1 && $0.at < 3 }, right = playing.count { at, frame in
            let box = boxes[Int((at * direct.frameRate + 0.01).rounded(.down))]
            return frame?.focusFrame.map { $0.x == box?.x && $0.y == box?.y } ?? (box == nil)
        }
        #expect(playing.count > 30 && Double(right) > 0.9 * Double(playing.count), "\(right) of \(playing.count)")
        #expect(fs.state.withLock { $0.other } - before <= 20, "\(fs.state.withLock { $0.other } - before) reads")
        player.seek(to: 15)
        try await until("a frame there") { player.focus?.focusFrame != nil }
    }
}
