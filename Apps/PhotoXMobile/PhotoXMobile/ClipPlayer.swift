import AVFoundation
import Observation
import PhotoXFiles
import PhotoXModel
import PhotoXOverlay
import UIKit

/// Plays one video clip in the viewer: its proxy when it has one, the full
/// video when asked for (the RAW switch) or when there's no proxy. Loops,
/// starts muted, and scrubs one exact seek at a time. The clip's picture
/// stays under the video until its first frame is ready, and one version
/// stays on screen until the other is ready at the same moment, so nothing
/// flashes.
@MainActor @Observable
final class ClipPlayer {
    /// The video layers to show, back to front (two while switching).
    private(set) var layers: [AVPlayerLayer] = []
    /// Playing, or about to (waiting for data).
    private(set) var isPlaying = false
    /// It has waited for data a second or more (a slow connection).
    private(set) var isWaiting = false
    @ObservationIgnored private var waitingSince: Task<Void, Never>?
    /// Seconds from the start.
    private(set) var position = 0.0 { didSet { showFocus(); front?.stream?.playhead(position, of: duration) } }
    private(set) var duration: Double
    /// The full video is asked for (on screen, or getting ready).
    private(set) var wantsFull: Bool
    /// The full video is on screen.
    private(set) var showsFull: Bool
    private(set) var isScrubbing = false
    /// Nothing can be played: why.
    private(set) var problem: String?
    /// The full video couldn't be played, and the proxy plays on: why.
    private(set) var fullProblem: String?

    /// Draws the camera's focus frame of the picture on screen (nil: none).
    /// Called as it plays, straight to the view: SwiftUI needn't redraw the
    /// viewer thirty times a second.
    @ObservationIgnored var onFocus: ((AFOverlay?) -> Void)? { didSet { showFocus() } }
    /// Off: nothing is read for it.
    @ObservationIgnored var wantsFocus = false { didSet { if wantsFocus != oldValue { showFocus() } } }
    /// What `onFocus` drew last (tests).
    @ObservationIgnored private(set) var focus: AFOverlay?
    @ObservationIgnored private let focusFrames: ClipFocus

    let hasProxy: Bool
    private let main: PhotoFile
    private let proxy: PhotoFile?
    private let folder: URL
    private let fs: any FileSystem
    private let tuning: VideoStream.Tuning?
    private let frame: Double

    /// Sound on: the app's choice, for every clip until PhotoX quits.
    var isMuted: Bool {
        didSet { applySound() }
    }

    /// One version of the clip.
    @MainActor private final class Track {
        let player: AVPlayer
        let item: AVPlayerItem
        let layer: AVPlayerLayer
        let isFull: Bool
        /// Feeds it from a saved server; nil: it reads the file itself.
        let stream: VideoStream?
        var watching: [any NSObjectProtocol] = []
        var observations: [NSKeyValueObservation] = []
        var clock: Any?
        /// Where it's going, while it is, and who's told once it's there.
        private var goal: CMTime?
        private var arrived: (@MainActor () -> Void)?
        /// Counts seeks: the one that's superseded says nothing.
        private var seeks = 0
        private var waits = false

        /// To `time`, exactly. `done` is called once: when it's there, a
        /// newer seek took over, or it ended.
        func seek(to time: CMTime, then done: @escaping @MainActor () -> Void) {
            let before = arrived
            goal = time
            arrived = done
            go(time)
            before?()
        }

        private func go(_ time: CMTime) {
            seeks += 1
            let mine = seeks
            stream?.needed(true)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in if let self, self.seeks == mine { self.landed() } }
            }
        }

        private func landed() {
            goal = nil
            stream?.needed(waits)
            let done = arrived
            arrived = nil
            done?()
        }

        /// It waits for data to play on, or doesn't.
        func waits(_ now: Bool) {
            waits = now
            stream?.needed(now || goal != nil)
        }

        /// It asks for nothing though it needs something: the same place
        /// again makes it ask.
        func nudge() {
            guard waits || goal != nil else { return }
            go(goal ?? player.currentTime())
        }

        init(_ file: PhotoFile, in folder: URL, using fs: any FileSystem, isFull: Bool, tuning: VideoStream.Tuning?) {
            let (asset, stream) = VideoStream.asset(file, in: folder, using: fs, tuning: tuning)
            self.stream = stream
            item = AVPlayerItem(asset: asset)
            player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .none
            // A TV shows PhotoX's own picture of the shoot.
            player.allowsExternalPlayback = false
            layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            self.isFull = isFull
        }

        func end() {
            player.pause()
            if let clock { player.removeTimeObserver(clock) }
            clock = nil
            observations.forEach { $0.invalidate() }
            observations = []
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
            layer.player = nil
            player.replaceCurrentItem(with: nil)
            stream?.close()
            seeks += 1
            landed()
        }
    }

    private var front: Track?
    private var incoming: Track?
    /// Counts version switches: a late step of an older one does nothing.
    private var switches = 0
    /// The one on screen stands still until the other version is ready at
    /// its picture (a slow connection couldn't catch up with it).
    private(set) var holding = false
    /// The newest moment asked for, while a seek is under way.
    private var target: Double?
    private var seeking = false
    private var playsAfterScrub = false

    /// `folder`: a folder on this device, a card, a drive or a Files share
    /// (AVFoundation reads the file itself, not through `FileSystem`), or on
    /// a saved server (`VideoStream`).
    init(_ clip: Clip, info: ClipInfo?, in folder: URL, muted: Bool, fs: any FileSystem = LocalFileSystem(), tuning: VideoStream.Tuning? = nil) {
        self.tuning = tuning
        main = clip.main
        proxy = clip.proxy
        self.folder = folder
        self.fs = fs
        hasProxy = clip.proxy != nil
        duration = max(info?.duration ?? 0, 0)
        frame = info?.frameRate.map { 1 / max($0, 1) } ?? 1 / 30
        isMuted = muted
        wantsFull = clip.proxy == nil
        showsFull = clip.proxy == nil
        // (Without a proxy: a second of a full 4K video's is two reads, about
        // 2 MB together, a sixteenth of the video itself.)
        focusFrames = ClipFocus(clip.proxy?.url(in: folder) ?? clip.main.url(in: folder), using: fs)
        let track = Track(proxy ?? main, in: folder, using: fs, isFull: clip.proxy == nil, tuning: tuning)
        front = track
        layers = [track.layer]
        watch(track)
        applySound()
        focusFrames.onLoad = { [weak self] in self?.showFocus() }
    }

    private func showFocus() {
        guard let onFocus, front != nil else { return }
        focus = wantsFocus ? focusFrames.overlay(at: position) : nil
        onFocus(focus)
    }

    /// Ends it for good: the file is let go.
    func close() {
        switches += 1
        isPlaying = false
        incoming?.end()
        front?.end()
        incoming = nil
        front = nil
        layers = []
        waiting(false)
        ClipSound.set(false, for: self)
    }

    // MARK: Playing

    func play() {
        guard problem == nil else { return }
        isPlaying = true
        guard !isScrubbing else {
            playsAfterScrub = true
            return
        }
        // Held for the other version: it starts when that's there.
        if !holding { front?.player.play() }
    }

    func pause() {
        isPlaying = false
        playsAfterScrub = false
        guard let front else { return }
        front.player.pause()
        // The picture it stopped on: the last tick can be one behind, and a
        // step from there would stay on it.
        let now = front.player.currentTime().seconds
        if !isScrubbing, !seeking, target == nil, now.isFinite { position = min(max(now, 0), duration) }
    }

    func toggle() { isPlaying ? pause() : play() }

    private func applySound() {
        front?.player.isMuted = isMuted
        // Never two sounds while switching.
        incoming?.player.isMuted = true
        guard front != nil else { return }
        ClipSound.set(!isMuted, for: self)
    }

    // MARK: Moving

    /// To `seconds`, exactly. While one seek runs only the newest is kept,
    /// so a drag never queues up behind the picture.
    func seek(to seconds: Double) {
        let goal = min(max(seconds, 0), max(duration - frame, 0))
        position = goal
        target = goal
        if !seeking { nextSeek() }
    }

    private func nextSeek() {
        guard let goal = target, let front else { return }
        target = nil
        seeking = true
        front.seek(to: Self.time(goal)) { [weak self] in
            guard let self else { return }
            self.seeking = false
            self.nextSeek()
        }
    }

    func beginScrub() {
        guard !isScrubbing else { return }
        isScrubbing = true
        playsAfterScrub = isPlaying
        front?.player.pause()
    }

    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        if playsAfterScrub, !holding { front?.player.play() }
        playsAfterScrub = false
    }

    /// `frames` pictures on (negative: back), paused.
    func step(_ frames: Int) {
        pause()
        // From the middle of the picture shown: its start can round to the one before.
        let now = (position / frame + 0.01).rounded(.down)
        seek(to: (now + Double(frames) + 0.5) * frame)
    }

    func skip(_ seconds: Double) { seek(to: position + seconds) }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }

    // MARK: Proxy and full video

    /// The RAW switch: full video ↔ proxy, at the same moment.
    func toggleFull() {
        guard hasProxy, let front else { return }
        wantsFull.toggle()
        fullProblem = nil
        switches += 1
        incoming?.end()
        incoming = nil
        layers = [front.layer]
        guard wantsFull != front.isFull else { return }
        let track = Track(wantsFull ? main : (proxy ?? main), in: folder, using: fs, isFull: wantsFull, tuning: tuning)
        track.player.isMuted = true
        incoming = track
        layers.append(track.layer)
        track.layer.opacity = 0
        watch(track)
        let mine = switches
        Task { await bringIn(track, switch: mine, lead: 0.5) }
    }

    /// Gets `track` ready a little ahead of the one on screen, and swaps
    /// them as that moment comes.
    private func bringIn(_ track: Track, switch mine: Int, lead: Double) async {
        var lead = lead
        defer { hold(false) }
        while mine == switches, let front {
            let running = isPlaying && !isScrubbing && !holding
            let ahead = front.player.currentTime().seconds + (running ? lead : 0)
            // Near the end it would be past the loop: from the start. Paused,
            // the last picture is where it stays.
            let last = max(duration - frame, 0)
            let goal = ahead < last ? ahead : running ? 0 : last
            guard await ready(track, switch: mine) else { return }
            await withCheckedContinuation { there in track.seek(to: Self.time(goal)) { there.resume() } }
            guard mine == switches else { return }
            guard await shown(track, switch: mine) else { return }
            let now = front.player.currentTime().seconds
            if running, isPlaying, !isScrubbing {
                let wait = goal - now
                // It took longer than planned: again, with more room.
                if wait < 0, goal > 0 {
                    if lead < 4 { lead *= 2 } else { hold(true) }
                    continue
                }
                if wait > 0, wait < 5 {
                    try? await Task.sleep(for: .seconds(wait))
                    guard mine == switches else { return }
                    // Paused, scrubbed or moved while waiting: from there.
                    let here = front.player.currentTime().seconds
                    if !isPlaying || isScrubbing || target != nil || seeking || abs(here - goal) > 0.25 { continue }
                }
            } else if abs(goal - min(now, last)) > frame / 2 || target != nil || seeking {
                // Moved meanwhile (paused, scrubbed): to where it is now.
                try? await Task.sleep(for: .milliseconds(20))
                continue
            }
            guard mine == switches else { return }
            swap(to: track)
            return
        }
    }

    /// It should play, and doesn't: a call, unplugged headphones, a card
    /// pulled out.
    private func wasStopped(_ track: Track) -> Bool {
        track === front && !holding && isPlaying && !isScrubbing
            && track.player.timeControlStatus == .paused && track.player.rate == 0
    }

    private func hold(_ now: Bool) {
        guard now != holding else { return }
        holding = now
        if now { front?.player.pause() } else if isPlaying, !isScrubbing { front?.player.play() }
    }

    private func swap(to track: Track) {
        waiting(false)
        let old = front
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.layer.opacity = 1
        CATransaction.commit()
        front = track
        incoming = nil
        showsFull = track.isFull
        applySound()
        if isPlaying, !isScrubbing { track.player.play() }
        layers = [track.layer]
        old?.end()
    }

    /// Waits until the item can play; false when it can't, or isn't wanted
    /// any more.
    private func ready(_ track: Track, switch mine: Int) async -> Bool {
        while mine == switches {
            switch track.item.status {
            case .readyToPlay: return true
            case .failed: return false   // `failed(_:)` deals with it
            default: try? await Task.sleep(for: .milliseconds(10))
            }
        }
        return false
    }

    private func shown(_ track: Track, switch mine: Int) async -> Bool {
        while mine == switches {
            if track.layer.isReadyForDisplay { return true }
            if track.item.status == .failed { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    // MARK: Watching

    private func watch(_ track: Track) {
        track.stream?.onStarved = { [weak track] in Task { @MainActor in track?.nudge() } }
        track.stream?.onProblem = { [weak self, weak track] reason in
            Task { @MainActor in
                guard let self, let track else { return }
                self.failed(track, reason)
            }
        }
        track.clock = track.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self, weak track] time in
            MainActor.assumeIsolated {
                guard let self, let track, track === self.front, !self.isScrubbing, self.target == nil, !self.seeking, time.seconds.isFinite else { return }
                self.position = min(max(time.seconds, 0), self.duration)
            }
        }
        track.watching.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: track.item, queue: .main
        ) { [weak self, weak track] _ in
            MainActor.assumeIsolated {
                guard let self, let track, track === self.front, self.isPlaying else { return }
                self.seek(to: 0)
                if !self.isScrubbing { track.player.play() }
            }
        })
        // It stopped without being asked: a card pulled out, a phone call,
        // headphones unplugged.
        track.watching.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: track.item, queue: .main
        ) { [weak self, weak track] note in
            let reason = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error)?.localizedDescription ?? "it stopped"
            MainActor.assumeIsolated {
                guard let self, let track else { return }
                self.failed(track, reason)
            }
        })
        track.observations.append(track.player.observe(\.timeControlStatus) { [weak self, weak track] _, _ in
            Task { @MainActor in
                guard let self, let track, track === self.front else { return }
                let waits = track.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                track.waits(waits)
                self.waiting(waits)
                // Pressed Play just after Pause, it still says paused for a
                // moment: only one that stays so was stopped.
                guard self.wasStopped(track) else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if self.wasStopped(track) { self.pause() }
            }
        })
        track.observations.append(track.item.observe(\.status) { [weak self, weak track] item, _ in
            if item.status == .readyToPlay {
                // The file's index didn't say how long it is.
                let seconds = item.duration.seconds
                Task { @MainActor in
                    guard let self, self.duration <= 0, seconds.isFinite, seconds > 0 else { return }
                    self.duration = seconds
                }
            }
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription ?? "unknown error"
            Task { @MainActor in
                guard let self, let track else { return }
                self.failed(track, reason)
            }
        })
    }

    /// Said once it has lasted a second, so it doesn't flicker.
    private func waiting(_ now: Bool) {
        guard now else {
            waitingSince?.cancel()
            waitingSince = nil
            if isWaiting { isWaiting = false }
            return
        }
        guard waitingSince == nil else { return }
        waitingSince = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.isWaiting = true
        }
    }

    private func failed(_ track: Track, _ given: String) {
        // The server's own reason, where there's one.
        let reason = track.stream?.problem ?? given
        if track === incoming {
            // The version on screen plays on.
            incoming = nil
            switches += 1
            wantsFull = !track.isFull
            if track.isFull { fullProblem = "The full video couldn’t be played: \(reason)" }
            if let front { layers = [front.layer] }
            track.end()
        } else if track === front, problem == nil {
            isPlaying = false
            waiting(false)
            track.player.pause()
            problem = "Couldn’t play this video: \(reason)"
        }
    }
}

/// The app's audio session for clips. Off (every clip until the user turns
/// sound on): whatever else is playing plays on. On, while any window's clip
/// has its sound on: clips are heard with the silent switch on too, as in
/// Photos.
@MainActor
enum ClipSound {
    private(set) static var isOn = false
    /// Players with their sound on.
    private static var heard: Set<ObjectIdentifier> = []
    private static var ending: Task<Void, Never>?
    /// From one clip to the next the session stays on: other apps' sound
    /// mustn't come back for a moment between them.
    static let lingers: Duration = .seconds(1)

    static func set(_ on: Bool, for player: ClipPlayer) {
        let id = ObjectIdentifier(player)
        if on { heard.insert(id) } else { heard.remove(id) }
        let session = AVAudioSession.sharedInstance()
        if !heard.isEmpty {
            ending?.cancel()
            ending = nil
            guard !isOn else { return }
            isOn = true
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        } else if isOn {
            guard ending == nil else { return }
            ending = Task {
                try? await Task.sleep(for: lingers)
                guard !Task.isCancelled else { return }
                ending = nil
                isOn = false
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? session.setCategory(.ambient, options: .mixWithOthers)
            }
        } else if session.category != .ambient {
            // A muted player must not stop the user's music either.
            try? session.setCategory(.ambient, options: .mixWithOthers)
        }
    }
}
