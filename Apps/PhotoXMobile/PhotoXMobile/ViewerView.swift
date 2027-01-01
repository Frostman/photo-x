import AVFoundation
import Observation
import PhotoXFiles
import PhotoXImaging
import PhotoXIndexing
import PhotoXModel
import PhotoXOverlay
import PhotoXSidecar
import SwiftUI
import UIKit

/// The viewer's state: which photo shows and its decoded images. Decodes
/// run off the main actor, at most `maxLoads` at a time, newest want first:
/// a held arrow passes photos faster than they load, so a photo passed by
/// is never read (only the loads already under way finish).
///
/// Each photo opens as its HIF/JPG. "Show RAW" (or the zoom crossing 100%
/// with "Switch to RAW above 100%" on) decodes its ARW; the HIF/JPG stays on
/// screen until the RAW is ready. Nothing switches back on its own; the next
/// photo opens as its HIF/JPG again.
@MainActor @Observable
final class ViewerModel {
    typealias Key = ImageCache.Key

    let folder: URL
    let photos: [IndexedPhoto]
    /// The shoot's bursts, by position in `photos`.
    let bursts: Bursts
    private(set) var index: Int
    /// What's on screen: screen size, then full size once zoomed in.
    private(set) var image: CGImage?
    /// Which image `image` is.
    private(set) var shown: Key?
    private(set) var problem: String?
    /// Which image of the current photo is wanted (shown once decoded).
    private(set) var variant = ImageLoader.Variant.standard
    /// Why the current photo's RAW couldn't be shown (it stays on HIF/JPG).
    private(set) var rawProblem: String?
    /// Zoom as a share of 100% (1 = one photo pixel per screen pixel).
    var zoom: Double = 0
    /// Each zoom report with the photo width it was measured by (the image
    /// view's, which may lag `photoWidth` for a moment when the image
    /// changes): one value, so the two never come apart.
    var zoomReport = ZoomReport(zoom: 0, width: 0)

    struct ZoomReport: Equatable {
        var zoom: Double
        var width: CGFloat
    }
    /// Zoomed in past fit, where swipes wait (the guided tour says so).
    var zoomedIn = false
    /// Bumped to toggle Fit ↔ 100% (Space).
    private(set) var zoomToggles = 0

    /// Loads under way at once: the current photo and one more.
    static let maxLoads = 2
    /// Waits before the quiet retries of a failed read: 12 s in all before
    /// it's said (more on a share, where each read may wait for its timeout).
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(8)]

    /// Plays the video clip on screen (nil on a photo, and for a moment
    /// after coming to a clip: one passed by is never opened).
    private(set) var clipPlayer: ClipPlayer?
    /// Whether a clip starts by itself, and with sound (set by the window).
    @ObservationIgnored var clipStart: @MainActor () -> (plays: Bool, sound: Bool) = { (false, false) }
    @ObservationIgnored private var clipTask: Task<Void, Never>?
    static let clipDelay: Duration = .milliseconds(150)

    let fs: any FileSystem
    private let cache: ImageCache
    /// The long side, in pixels, that screen-size images are decoded to.
    private var screenPixels: Int
    private let byID: [String: IndexedPhoto]
    /// What the current photo needs, most wanted first (see `plan`).
    private var wanted: [Key] = []
    private var loading: Set<Key> = []
    /// Loads started since the photo was shown: each is tried once, so an
    /// image the cache dropped to make room isn't read again and again.
    private var attempted: Set<Key> = []
    /// Images that couldn't be loaded, with why (tried again when their
    /// photo is shown, not while passing by as a neighbour).
    private var failures: [Key: String] = [:]
    /// Waits before each quiet retry of the current photo's read that
    /// failed (a card or share that stopped answering for a moment); the
    /// failure shows once they're used up.
    private let retryDelays: [Duration]
    /// Quiet retries used per image of the current photo.
    private var retries: [Key: Int] = [:]
    /// Retries waiting to run.
    private var retrying: Set<Key> = []
    /// Counts `show`s: a retry from an earlier showing does nothing.
    private var shownGeneration = 0
    /// When the full size last failed: zooming in again tries it again,
    /// at most every few seconds.
    private var fullSizeFailedAt: Double?
    /// Zoomed in past fit: the full-size image is wanted.
    private var wantsFull = false
    /// The zoom last reported for this photo (nil until its first report),
    /// and the "100% is" mode it was measured in.
    private var lastZoom: Double?
    private var lastZoomPerPoint = false
    /// The width 100% was measured by in that report.
    private var lastZoomWidth: CGFloat = 0
    /// The RAW's full width, upright, from its decode (`photoWidth` while
    /// it shows).
    private var rawWidth: (photoID: String, width: CGFloat)?
    /// Set when the viewer closes: nothing more is loaded.
    private var closed = false
    /// iOS's low-memory warning, observed while the viewer is open.
    private var memoryWarnings: (any NSObjectProtocol)?

    /// Positions in `photos` of the photos the grid's filter shows, read
    /// live (nil: all of them). Navigation goes only to these; the photo on
    /// screen stays even when it stops matching.
    private let shownProvider: @MainActor () -> [Int]?
    /// What the photos are called on screen.
    let names: ShootNames

    init(folder: URL, photos: [IndexedPhoto], bursts: Bursts? = nil, startAt id: String, names: ShootNames = .plain, fs: any FileSystem, screenPixels: Int,
         shown: @escaping @MainActor () -> [Int]? = { nil }, retryDelays: [Duration] = ViewerModel.retryDelays) {
        self.retryDelays = retryDelays
        self.folder = folder
        self.photos = photos
        self.bursts = bursts ?? Bursts(photos)
        self.names = names
        shownProvider = shown
        self.fs = fs
        self.screenPixels = screenPixels
        byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        index = photos.firstIndex { $0.id == id } ?? 0
        cache = ImageCache(limitBytes: Self.cacheLimit(screenPixels: screenPixels))
        show()
        warmUpRAW()
        memoryWarnings = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lowOnMemory() }
        }
    }

    /// iOS is short of memory: keep only the image on screen (and what the
    /// current photo still waits for); neighbours are read again on the
    /// next step.
    func lowOnMemory() {
        let id = current.id
        wanted.removeAll { $0.photoID != id }
        cache.retain(only: Set(wanted + [shown].compactMap(\.self)))
    }

    /// Bytes of decoded images held (tests).
    var cachedBytes: Int { cache.bytes }

    /// About 4 screen-size images plus one full size, at 4 bytes a pixel.
    static func cacheLimit(screenPixels: Int) -> Int { 4 * screenPixels * screenPixels * 3 + 260_000_000 }

    /// The viewer's long side changed (a Duo unfolded, an iPad window
    /// resized). Noticeably larger: screen-size images are decoded again at
    /// the new size (what's shown stays until they're ready). Smaller: the
    /// sharper images already decoded are kept.
    func screenChanged(pixels: Int) {
        guard pixels > screenPixels + screenPixels / 10 else { return }
        screenPixels = pixels
        cache.setLimit(Self.cacheLimit(screenPixels: pixels))
        let keep = shown.map { Set([$0]) } ?? []
        cache.retain(only: keep.filter(\.fullSize))
        attempted = attempted.filter(\.fullSize)
        plan()
    }

    /// Core Image's first RAW decode in a session takes seconds; do it
    /// once, tiny and in the background, so the first "Show RAW" (or the
    /// switch at 100%) doesn't wait for it. Reads one ARW once per launch.
    private func warmUpRAW() {
        guard !RawDecoder.isWarm, hasRAW else { return }
        let fs = self.fs, folder = self.folder, photo = current.photo
        Task.detached(priority: .utility) {
            await BlockingIO.run {
                guard let data = try? ImageLoader.readRAW(photo, in: folder, using: fs) else { return }
                RawDecoder.warmUp(with: data, kind: ImageLoader.rawKind(photo))
            }
        }
    }

    var current: IndexedPhoto { photos[index] }

    /// Whether any load is under way or waiting to be tried again (tests).
    var isLoading: Bool { !loading.isEmpty || !retrying.isEmpty }
    /// Whether a failed read waits to be tried again (tests).
    var waitsToRetry: Bool { !retrying.isEmpty }

    /// The current photo has a RAW this device can decode.
    var hasRAW: Bool { ImageLoader.canDecodeRAW(current.photo, cameraModel: current.metadata?.model) }
    var showsRAW: Bool { shown?.raw == true }
    /// RAW asked for, not on screen yet.
    var rawLoading: Bool { variant == .raw && !showsRAW }

    /// The full width in pixels, upright, of the image shown (0 when
    /// unknown): the RAW's while it shows (its HIF/JPG may be smaller, shot
    /// at M or S size), else the photo's.
    var photoWidth: CGFloat {
        if let shown, shown.raw, let rawWidth, rawWidth.photoID == shown.photoID { return rawWidth.width }
        guard let size = current.metadata?.pixelSize else { return 0 }
        switch current.metadata?.displayOrientation ?? .up {
        case .left, .right, .leftMirrored, .rightMirrored: return CGFloat(size.height)
        default: return CGFloat(size.width)
        }
    }

    /// Positions of the shown photos, in order.
    var shownPositions: [Int] { shownProvider() ?? Array(photos.indices) }

    /// The current photo among the shown ones: its 0-based place (where it
    /// would be when it isn't shown), how many are shown, and whether it is.
    var shownPlace: (position: Int, count: Int, isShown: Bool) {
        let list = shownPositions
        let i = WindowModel.Shoot.insertionPoint(of: index, in: list)
        return (i, list.count, i < list.count && list[i] == index)
    }

    /// The photo `step` shown photos away (as far as there are, like the
    /// Mac's ⌥ arrows), or nil when there's none that way.
    func target(by step: Int) -> Int? {
        guard step != 0 else { return nil }
        let list = shownPositions
        guard !list.isEmpty else { return nil }
        let i = WindowModel.Shoot.insertionPoint(of: index, in: list)
        let exact = i < list.count && list[i] == index
        let t = min(max(step > 0 ? (exact ? i : i - 1) + step : i + step, 0), list.count - 1)
        let next = list[t]
        guard step > 0 ? next > index : next < index else { return nil }
        return next
    }

    func canGo(by step: Int) -> Bool { target(by: step) != nil }

    // MARK: Bursts

    /// The current photo's place in its burst, among the burst's shown
    /// frames (1-based; where it would be when it isn't shown), or nil
    /// when it isn't in a burst.
    var burstPlace: (frame: Int, count: Int)? { Self.burstPlace(of: index, shown: shownPositions, bursts: bursts) }

    nonisolated static func burstPlace(of index: Int, shown: [Int], bursts: Bursts) -> (frame: Int, count: Int)? {
        guard let range = bursts.range(at: index) else { return nil }
        let from = WindowModel.Shoot.insertionPoint(of: range.lowerBound, in: shown)
        let list = Array(shown[from...].prefix { range.contains($0) })
        let i = WindowModel.Shoot.insertionPoint(of: index, in: list)
        let isShown = i < list.count && list[i] == index
        return (i + (isShown ? 1 : 0), list.count)
    }

    /// The first shown frame of the next (`forward`) or previous burst, or
    /// nil when there's none that way.
    func burstTarget(forward: Bool) -> Int? {
        Self.burstTarget(from: index, forward: forward, shown: shownPositions, bursts: bursts)
    }

    nonisolated static func burstTarget(from index: Int, forward: Bool, shown list: [Int], bursts: Bursts) -> Int? {
        let here = bursts.burst(at: index)
        func other(_ p: Int) -> Int? { bursts.burst(at: p).flatMap { $0 == here ? nil : $0 } }
        let near = forward ? list.first { $0 > index && other($0) != nil } : list.last { $0 < index && other($0) != nil }
        guard let burst = near.flatMap(other) else { return nil }
        return list.first { bursts.burst(at: $0) == burst }
    }

    /// Home / End would move: the first or last shown photo isn't this one.
    var canGoFirst: Bool { shownPositions.first.map { $0 != index } ?? false }
    var canGoLast: Bool { shownPositions.last.map { $0 != index } ?? false }

    /// `step` shown photos on (negative: back).
    func go(by step: Int) {
        guard let next = target(by: step) else { return }
        index = next
        show()
    }

    /// To the `n`th shown photo (0-based, kept in range): first, last, ⌘J.
    func go(toShown n: Int) {
        let list = shownPositions
        guard !list.isEmpty else { return }
        go(to: list[min(max(n, 0), list.count - 1)])
    }

    /// To the photo at `target` in the shoot.
    func go(to target: Int) {
        guard target != index, photos.indices.contains(target) else { return }
        index = target
        show()
    }

    /// Fit ↔ 100% around the middle of the screen.
    func toggleZoom() { zoomToggles += 1 }

    /// The nearest photo forward (`forward`) or back that `isUnrated`
    /// accepts, or nil.
    func unrated(forward: Bool, _ isUnrated: (IndexedPhoto) -> Bool) -> Int? {
        let list = shownPositions
        let i = WindowModel.Shoot.insertionPoint(of: index, in: list)
        if forward {
            let from = i < list.count && list[i] == index ? i + 1 : i
            return list[from...].first { isUnrated(photos[$0]) }
        }
        return list[..<i].last { isUnrated(photos[$0]) }
    }

    /// The viewer closed: loads under way finish, nothing new starts.
    func close() {
        closed = true
        endClip()
        wanted = []
        retrying = []
        if let memoryWarnings { NotificationCenter.default.removeObserver(memoryWarnings) }
        memoryWarnings = nil
    }

    /// RAW ↔ HIF/JPG for the current photo (the details panel's button).
    func toggleRAW() {
        guard hasRAW else { return }
        if variant == .raw {
            variant = .standard
            // Back at once to what's already decoded.
            let id = current.id
            for key in [Key(photoID: id, fullSize: true), Key(photoID: id, fullSize: false)]
            where key.fullSize == wantsFull || !key.fullSize {
                if let ready = cache.image(key) {
                    display(ready, key)
                    break
                }
            }
        } else {
            variant = .raw
            // Asked for by hand: a failed RAW is tried again.
            rawProblem = nil
            for full in [false, true] {
                let key = Key(photoID: current.id, fullSize: full, raw: true)
                failures[key] = nil
                attempted.remove(key)
            }
        }
        plan()
    }

    /// "Switch to RAW above 100%": only when the zoom crosses up to 100%
    /// while the HIF/JPG shows, never back (as on the Mac).
    nonisolated static func switchesToRAW(previous: Double, now: Double, showingStandard: Bool,
                                          setting: Bool, hasRAW: Bool) -> Bool {
        let hundred = 0.995
        return setting && hasRAW && showingStandard && previous < hundred && now >= hundred
    }

    /// The zoom changed (the image view reports it). `perPoint`: the "100%
    /// is" mode it's measured in; a report after that mode changed, or
    /// measured by another width (the RAW came in, or back to the HIF/JPG),
    /// is a new start, never a crossing (the number jumps with no zoom
    /// gesture). `measured`: the width the image view measured it by (nil:
    /// `photoWidth`).
    func zoomChanged(to now: Double, autoRAW: Bool, perPoint: Bool = false, width measured: CGFloat? = nil) {
        // 0: no image yet (a new photo); its first real report is a start.
        guard now > 0 else {
            lastZoom = nil
            return
        }
        let width = measured ?? photoWidth
        defer { lastZoom = now; lastZoomPerPoint = perPoint; lastZoomWidth = width }
        guard let previous = lastZoom, perPoint == lastZoomPerPoint, width == lastZoomWidth,
              Self.switchesToRAW(previous: previous, now: now, showingStandard: variant == .standard && rawProblem == nil,
                                 setting: autoRAW, hasRAW: hasRAW) else { return }
        variant = .raw
        // A RAW shown earlier and let go of (back to the HIF/JPG by hand)
        // is decoded again.
        for full in [false, true] {
            let key = Key(photoID: current.id, fullSize: full, raw: true)
            failures[key] = nil
            attempted.remove(key)
        }
        plan()
    }

    /// Asks for the full-size image of the current photo (zoomed past fit).
    func needFullSize() {
        // A clip's picture has one size; its video is what's sharp.
        guard current.photo.clip == nil else { return }
        let key = Key(photoID: current.id, fullSize: true, raw: variant == .raw)
        guard shown != key else { return }
        wantsFull = true
        if let full = cache.image(key) {
            display(full, key)
            return
        }
        if failures[key] != nil, !loading.contains(key), !retrying.contains(key),
           let failedAt = fullSizeFailedAt, ProcessInfo.processInfo.systemUptime - failedAt > 3 {
            // A new zoom after a failed read (a card hiccup) tries once more.
            failures[key] = nil
            attempted.remove(key)
        }
        plan()
    }

    private func show() {
        let id = current.id
        variant = .standard
        wantsFull = false
        lastZoom = nil
        // Reported again for this photo: the same fit value as the last
        // photo's would otherwise not count as a change, and a jump to 100%
        // would then look like the photo's first report, not a crossing.
        zoom = 0
        zoomReport = ZoomReport(zoom: 0, width: 0)
        zoomedIn = false
        rawProblem = nil
        problem = nil
        let screen = Key(photoID: id, fullSize: false)
        shown = nil
        image = nil
        if let ready = cache.image(screen) { display(ready, screen) }
        // Coming to a photo tries it again (the card may be back).
        for full in [false, true] {
            for raw in [false, true] { failures[Key(photoID: id, fullSize: full, raw: raw)] = nil }
        }
        attempted = []
        fullSizeFailedAt = nil
        retries = [:]
        retrying = []
        shownGeneration += 1
        plan()
        startClip()
    }

    private func endClip() {
        clipTask?.cancel()
        clipTask = nil
        clipPlayer?.close()
        clipPlayer = nil
    }

    /// Opens the clip on screen for playing, once it has stayed there.
    private func startClip() {
        endClip()
        guard let clip = current.photo.clip, let info = current.clip else { return }
        clipTask = Task { [weak self] in
            try? await Task.sleep(for: Self.clipDelay)
            guard !Task.isCancelled, let self, !self.closed else { return }
            let start = self.clipStart()
            let player = ClipPlayer(clip, info: info, in: self.folder, muted: !start.sound, fs: self.fs)
            self.clipPlayer = player
            if start.plays { player.play() }
        }
    }

    /// Decides what to load: the wanted image of this photo (a RAW decode
    /// at screen size, or only at full size once zoomed in; while it
    /// decodes, the HIF/JPG shows), then the neighbours' HIF/JPG at screen
    /// size. Keeps nothing else, and only one full-size image.
    private func plan() {
        let id = current.id
        let screen = Key(photoID: id, fullSize: false)
        var next: [Key] = []
        if variant == .raw {
            if image == nil { next.append(screen) }
            next.append(Key(photoID: id, fullSize: wantsFull, raw: true))
        } else {
            next.append(screen)
            if wantsFull { next.append(Key(photoID: id, fullSize: true)) }
        }
        for n in [target(by: 1), target(by: -1)].compactMap(\.self) {
            next.append(Key(photoID: photos[n].id, fullSize: false))
        }
        wanted = next
        var keep = Set(next + [screen])
        if let shown, !shown.fullSize || shown.raw == (variant == .raw) { keep.insert(shown) }
        cache.retain(only: keep)
        pump()
    }

    /// Starts the most wanted loads there's room for.
    private func pump() {
        guard !closed else { return }
        for key in wanted where loading.count < Self.maxLoads {
            guard !loading.contains(key), !attempted.contains(key), cache.image(key) == nil,
                  failures[key] == nil, let photo = byID[key.photoID] else { continue }
            start(photo, key)
        }
    }

    private func start(_ photo: IndexedPhoto, _ key: Key) {
        if let clip = photo.photo.clip, clip.thumbnail == nil {
            startStill(clip, key)
            return
        }
        let file = key.raw ? photo.photo.raw : ImageLoader.source(of: photo.photo, embeddedJPEGs: photo.embeddedJPEGs)?.file
        guard let file else {
            finish(key, .failure(CocoaError(.fileNoSuchFile)), name: photo.photo.stem)
            return
        }
        loading.insert(key)
        attempted.insert(key)
        let fs = self.fs
        let folder = self.folder
        let maxSize = key.fullSize ? nil : screenPixels
        // Not holding the viewer: a read stuck on a dropped share mustn't
        // keep a closed viewer and its decoded images.
        Task.detached(priority: .userInitiated) { [weak self] in
            // Off Swift's pool: a read stuck on a dropped share holds a
            // Dispatch thread, not one the sidecar write queue needs.
            let result: Result<Decoded, any Error> = await BlockingIO.run {
                Result {
                    if key.raw {
                        let raw = try ImageLoader.loadRAWSized(photo.photo, in: folder, using: fs, maxPixelSize: maxSize)
                        return Decoded(image: raw.image, rawWidth: raw.fullSize.width)
                    }
                    // A lone ARW shows its largest embedded JPEG.
                    return Decoded(image: try ImageLoader.load(photo.photo, embeddedJPEGs: photo.embeddedJPEGs,
                                                               orientation: photo.metadata?.displayOrientation ?? .up, in: folder,
                                                               using: fs, maxPixelSize: maxSize))
                }
            }
            await MainActor.run { self?.finish(key, result, name: file.name, maxSize: maxSize) }
        }
    }

    /// A clip without the camera's thumbnail: a frame of its own.
    private func startStill(_ clip: Clip, _ key: Key) {
        loading.insert(key)
        attempted.insert(key)
        let folder = self.folder, pixels = screenPixels, fs = self.fs
        Task { [weak self] in
            let result: Result<Decoded, any Error>
            do {
                result = .success(Decoded(image: try await ClipStill.make(clip, in: folder, maxPixelSize: pixels, using: fs)))
            } catch {
                result = .failure(error)
            }
            self?.finish(key, result, name: clip.main.name)
        }
    }

    /// A decoded image, and for a RAW its full width, upright.
    private struct Decoded {
        var image: CGImage
        var rawWidth: CGFloat?
    }

    /// `maxSize`: the long side it was decoded to (nil: full size).
    private func finish(_ key: Key, _ result: Result<Decoded, any Error>, name: String, maxSize: Int? = nil) {
        loading.remove(key)
        let isCurrent = current.id == key.photoID
        switch result {
        case .success(let decoded):
            let loaded = decoded.image
            if isCurrent, let width = decoded.rawWidth, width > 0 { rawWidth = (key.photoID, width) }
            // Decoded for a screen that has grown since: shown meanwhile but
            // not kept, so it's decoded again at the new size.
            let outgrown = maxSize.map { $0 < screenPixels } ?? false
            // Kept only while still wanted (a held arrow may be far past it).
            if !outgrown, wanted.contains(key) || (isCurrent && key == Key(photoID: key.photoID, fullSize: false)) {
                cache.insert(loaded, for: key)
            }
            if isCurrent, accepts(key) { display(loaded, key) }
        case .failure(let error):
            failures[key] = "Couldn’t show \(name): \(error)"
            if isCurrent, key.raw {
                // Said only while the RAW is asked for: one no longer wanted
                // fails quietly (and doesn't block the switch at 100%). Not
                // tried again by itself: the HIF/JPG stays on screen, and
                // asking for the RAW again tries it.
                if variant == .raw {
                    rawProblem = "The RAW couldn’t be shown: \(error)"
                    variant = .standard
                    plan()
                    return
                }
            } else if isCurrent, Self.mayPass(error), retryLater(key) {
                // Its thumbnail and spinner stay meanwhile.
            } else {
                if key.fullSize, isCurrent { fullSizeFailedAt = ProcessInfo.processInfo.systemUptime }
                if isCurrent, image == nil { problem = failures[key] }
            }
        }
        pump()
    }

    /// A read that failed may work in a moment: a card or share that
    /// stopped answering, or a pulled card (ENOENT) that may come back. One
    /// that can't be decoded (or read short), no permission, a sign-in the
    /// server refused, or a server no longer saved or not the same, won't.
    nonisolated static func mayPass(_ error: any Error) -> Bool {
        guard let error = error as? FileSystemError else { return false }
        return !readsThatWontPass.contains(error.code)
    }

    nonisolated static let readsThatWontPass: Set<Int32> = [EACCES, EPERM, EAUTH, ENEEDAUTH, ENODEV, EINVAL, EISDIR,
                                                           ENOTDIR, ENAMETOOLONG, ELOOP]

    /// Tries `key` again after its next wait; false when they're used up.
    private func retryLater(_ key: Key) -> Bool {
        let tries = retries[key, default: 0]
        guard tries < retryDelays.count else { return false }
        retries[key] = tries + 1
        retrying.insert(key)
        let delay = retryDelays[tries], generation = shownGeneration
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            self?.retry(key, generation: generation)
        }
        return true
    }

    private func retry(_ key: Key, generation: Int) {
        guard generation == shownGeneration, retrying.remove(key) != nil, !closed,
              failures[key] != nil, !loading.contains(key) else { return }
        failures[key] = nil
        attempted.remove(key)
        pump()
    }

    /// Whether `key`, just decoded for the current photo, should replace
    /// what's on screen: never a RAW no longer asked for; the HIF/JPG beats
    /// nothing; then only the wanted variant, and full size over screen
    /// size, never the other way.
    private func accepts(_ key: Key) -> Bool {
        if key.raw, variant != .raw { return false }
        guard let shown else { return true }
        guard key.raw == (variant == .raw) else { return false }
        return shown.raw != key.raw || key.fullSize || !shown.fullSize
    }

    private func display(_ decoded: CGImage, _ key: Key) {
        image = decoded
        shown = key
        problem = nil
    }
}

/// S4: one photo, full screen, dark.
struct ViewerView: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    @State var model: ViewerModel
    @State private var showingSettings = false
    /// The TV's own image being made from the full size (see `showOnTV`).
    @State private var tvBase: Task<Void, Never>?
    @State private var showingHelp = false
    @State private var jumping = false
    /// "3 frames rejected" after G, for a moment (the number tells notes apart).
    @State private var rejectedNote: String?
    @State private var noteNumber = 0
    /// Share is copying or its sheet is up: the viewer's keys are off.
    @State private var sharing = false
    /// A view in this window: Share in the Duo's column looks for its item there.
    @State private var windowAnchor = ShareButton.Anchor()
    /// Share's alert when it's in the Duo's column.
    @State private var shareNote: ShareNote?
    struct ShareNote: Equatable { var title: String; var message: String }
    @State private var jumpText = ""
    /// The photo a score key is being saved for.
    @State private var scoringKey: String?
    /// The action being saved for `scoringKey`, and a key pressed meanwhile
    /// for that same photo (applied once the first is saved).
    @State private var scoringAction: ScoreAction?
    @State private var queuedKey: (id: String, action: ScoreAction)?
    @State private var panelHeight: CGFloat = 0
    @State private var viewSize: CGSize = .zero
    /// The photo area's width and the bottom row's pieces, measured: the
    /// filmstrip goes between the buttons and the score pill when it fits.
    @State private var areaWidth: CGFloat = 0
    @State private var bottomRow: CGSize = .zero
    @State private var scoreSize: CGSize = .zero
    /// The widest the bottom row and score pill have been at this width:
    /// the strip's place and padding come from these, so a wider position
    /// pill (a burst, more digits) or score pill doesn't move it per photo.
    @State private var rowWidest: CGFloat = 0
    @State private var scoreWidest: CGFloat = 0
    /// The position pill's height, where it's over the row (`narrow`).
    @State private var positionHeight: CGFloat = 0
    /// Room kept clear of a camera on the screen (the Duo's outer one).
    @State private var occlusion = EdgeInsets()
    /// A tap on a clip hides its bar, another shows it.
    @State private var clipBarHidden = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Details dock under the photo, as in Photos; a phone held sideways is
    /// too short for that, so there they dock on the side away from the
    /// rating buttons.
    private var panelOnSide: Bool { viewSize.width > viewSize.height && viewSize.height < 500 }
    private var panelEdge: Edge {
        panelOnSide ? (ratingSide == .leading ? .trailing : .leading) : .bottom
    }

    /// The side of the screen the iPhone Duo's column is on (nil: none, and
    /// the viewer keeps its own Grid, Details, Share, Zen and TV buttons).
    @Environment(\.barColumn) private var column
    /// The rating buttons' side: the thumb's, or beside the Duo's column
    /// wherever it is; left-handed puts them on the left edge.
    private var ratingSide: HorizontalEdge {
        app.settings.leftHanded ? .leading : (column ?? .trailing)
    }
    /// Label, Star and Reject as the Duo's column's items (Settings).
    private var ratingsInColumn: Bool { column != nil && app.settings.ratingButtonsInColumn }
    private var ratingCorner: Alignment { ratingSide == .leading ? .bottomLeading : .bottomTrailing }
    private var rowCorner: Alignment { ratingSide == .leading ? .bottomTrailing : .bottomLeading }
    static let sidePanelWidth: CGFloat = 340

    var body: some View {
        let open = app.detailsOpen
        let edge = panelEdge
        ZStack(alignment: edge == .bottom ? .bottom : edge == .leading ? .leading : .trailing) {
            // The photo shrinks to the space the panel leaves.
            photoArea
                .padding(.bottom, open && edge == .bottom ? panelHeight : 0)
                .padding(.leading, open && edge == .leading ? Self.sidePanelWidth : 0)
                .padding(.trailing, open && edge == .trailing ? Self.sidePanelWidth : 0)
            if open {
                DetailsPanel(photo: model.current, image: model.image,
                             burst: model.bursts.range(at: model.index).map { "Burst: frame \(model.index - $0.lowerBound + 1) of \($0.count)" },
                             edge: edge,
                             maxHeight: max(200, viewSize.height * 0.5),
                             raw: rawToggle,
                             openSettings: { showingSettings = true },
                             onClose: { setDetails(false) },
                             onHeight: { panelHeight = $0 })
                    .frame(width: edge == .bottom ? nil : Self.sidePanelWidth)
                    .transition(.move(edge: edge))
            }
        }
        .background(Color.black.ignoresSafeArea())
        .background { keys }
        .background(ShareButton.AnchorView(anchor: windowAnchor).accessibilityHidden(true))
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            viewSize = $0
            model.screenChanged(pixels: Int(max($0.width, $0.height) * displayScale))
        }
        // A TV shows the photo too: decoded for its size, the photo before
        // kept on it until this one is ready.
        .onChange(of: tvKey, initial: true) { showOnTV() }
        .onDisappear { tvBase?.cancel() }
        .onChange(of: phase) { if phase == .background { model.clipPlayer?.pause() } }
        .onChange(of: app.tv.decodePixels, initial: true) { _, now in
            if now > 0 { model.screenChanged(pixels: now) }
            showOnTV()
        }
        .onChange(of: model.zoomReport) { _, now in
            model.zoomChanged(to: now.zoom, autoRAW: app.settings.switchToRAWAbove100,
                              perPoint: app.settings.hundredPercentPerPoint, width: now.width)
        }
        .sheet(isPresented: $showingSettings) { SettingsView().appTextSize() }
        .sheet(isPresented: $showingHelp) { KeyboardHelp().appTextSize() }
        .alert("Go to photo", isPresented: $jumping) {
            TextField("1–\(model.shownPlace.count)", text: $jumpText)
                .keyboardType(.numbersAndPunctuation)
                .accessibilityIdentifier("jump.field")
            Button("Go") {
                if let n = Int(jumpText.trimmingCharacters(in: .whitespaces)) { model.go(toShown: max(n, 1) - 1) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .modifier(ScoringErrorAlert())
        .alert(shareNote?.title ?? "", isPresented: Binding { shareNote != nil } set: { if !$0 { shareNote = nil } }) {
            Button("OK") { shareNote = nil }
        } message: {
            Text(shareNote?.message ?? "")
        }
        .environment(\.colorScheme, .dark)
        .toolbar { columnItems }
        .columnBarVisibility(column)
    }

    /// Grid, Details, Share, Zen and TV in the iPhone Duo's column, where it
    /// shows one (the same IDs as under the photo elsewhere): the way back
    /// on top, where it never overflows; Share and TV go into "…" first.
    @ToolbarContentBuilder private var columnItems: some ToolbarContent {
        if column != nil {
            ToolbarItem(placement: .cancellationAction) {
                Button("Grid", systemImage: "square.grid.3x3") { app.closeViewer(at: model.current.id) }
                    .accessibilityIdentifier("viewer.close")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Details", systemImage: app.detailsOpen ? "info.circle.fill" : "info.circle") {
                    setDetails(!app.detailsOpen)
                }
                .accessibilityIdentifier("viewer.details")
                .accessibilityValue(app.detailsOpen ? "open" : "closed")
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareButton(photo: model.current.photo, folder: model.folder, fs: model.fs, sharing: $sharing,
                            isCurrent: { [model] id in model.current.id == id }, demo: app.isDemo,
                            inColumn: true, windowAnchor: windowAnchor, columnEdge: column,
                            report: { shareNote = ShareNote(title: $0, message: $1) })
            }
            .visibilityPriority(.low)
            if app.tv.available {
                ToolbarItem(placement: .topBarTrailing) { TVButton(tv: app.tv, inColumn: true) }
                    .visibilityPriority(.low)
            }
            // With the rating buttons here too it's beside the position pill:
            // the closed Duo's column has no room for both.
            if !ratingsInColumn {
                ToolbarItem(placement: .topBarTrailing) { ZenButton(inColumn: true) }
            }
            // At the bottom, in the order Settings gives; the last to go into "…".
            if ratingsInColumn, !app.zen {
                let buttons = app.settings.ratingButtons
                if buttons.count > 0 { ratingItem(buttons, 0) }
                if buttons.count > 1 { ratingItem(buttons, 1) }
                if buttons.count > 2 { ratingItem(buttons, 2) }
            }
        }
    }

    private func ratingItem(_ buttons: [RatingButton], _ i: Int) -> some ToolbarContent {
        let id = model.current.id
        return ToolbarItem(placement: .bottomBar) {
            ColumnRatingButton(button: buttons[i], photoID: id, marked: i == 0 && app.photoNeedsAttention(id),
                               rejectRest: rejectRest) { action, id in scored(action, id) }
        }
        .visibilityPriority(.high)
    }

    /// RAW ↔ HIF/JPG, or a clip's full video ↔ its proxy.
    private var rawToggle: RawToggle? {
        if let player = model.clipPlayer {
            return player.hasProxy ? RawToggle(showsRAW: player.wantsFull, problem: player.fullProblem, standardName: "proxy",
                                               fullName: "full video", toggle: { player.toggleFull() }) : nil
        }
        return model.hasRAW ? RawToggle(showsRAW: model.variant == .raw, problem: model.rawProblem,
                                        standardName: standardName, toggle: { model.toggleRAW() }) : nil
    }

    private func toggleClipSound() {
        guard let player = model.clipPlayer else { return }
        app.app.clipSoundOn = player.isMuted
        player.isMuted.toggle()
    }

    /// What the photo shows when not RAW: "HIF", "JPG" or a lone ARW's
    /// "embedded JPG".
    private var standardName: String {
        (model.current.photo.compressed ?? model.current.photo.clip?.main).map { Self.typeName($0.name) } ?? "embedded JPG"
    }

    private var tvKey: String { Self.tvKey(model) }

    /// Changes when the TV should get a new image: a new decode (the same
    /// photo sharper too), the photo's place in the shown photos, or its
    /// read failing.
    static func tvKey(_ model: ViewerModel) -> String {
        let image = model.image.map { "\(ObjectIdentifier($0).hashValue)" } ?? "-"
        let place = model.shownPlace
        return "\(image) \(String(describing: model.shown)) \(place.position) \(place.count) \(place.isShown) \(model.problem != nil)"
    }

    private func showOnTV() {
        tvBase?.cancel()
        let tv = app.tv
        guard let (image, shown, caption) = Self.sendToTV(model, tv) else { return }
        // The TV's own image, made from the full size at the TV's size.
        let pixels = tv.decodePixels
        let work = Task.detached(priority: .userInitiated) {
            TVModel.render(image, unit: CGRect(x: 0, y: 0, width: 1, height: 1),
                           pixels: CGSize(width: pixels, height: pixels))
        }
        tvBase = Task {
            let made = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            // Still this viewer's image (the viewer or the shoot may have closed).
            guard !Task.isCancelled, let made, model.shown == shown, app.viewer === model else { return }
            tv.show(made.0, photoID: shown.photoID, currentID: model.current.id, caption: caption, raw: shown.raw)
        }
    }

    /// Tells `tv` what the viewer shows. Returns the full-size image the TV
    /// still needs an image of its own made from (zoomed in, and the TV has
    /// none of this photo and kind yet), with its key and caption.
    static func sendToTV(_ model: ViewerModel, _ tv: TVModel) -> (image: CGImage, shown: ViewerModel.Key, caption: String)? {
        let place = model.shownPlace
        let caption = TVModel.caption(name: model.names.name(model.current.photo), position: place.position,
                                      count: place.count, isShown: place.isShown)
        guard let image = model.image, let shown = model.shown, shown.photoID == model.current.id else {
            tv.dropDetail()
            // It couldn't be read: the TV says so (while it loads, the photo
            // before stays on).
            if model.problem != nil { tv.showProblem(photoID: model.current.id, caption: caption) }
            return nil
        }
        // The full size (zoomed in) only while it's the image on the phone:
        // the TV draws its sharp parts from the viewer's own copy, never
        // keeping one past the viewer's bounded cache.
        if shown.fullSize {
            tv.showDetail(image, photoID: shown.photoID, currentID: model.current.id, raw: shown.raw)
            // The TV already shows this photo: its caption follows its place
            // (a filter may have changed it).
            if let onTV = tv.image, tv.photoID == shown.photoID {
                tv.show(onTV, photoID: shown.photoID, currentID: model.current.id, caption: caption, raw: tv.imageRAW)
            }
            // The TV's own image must be this one's kind (its RAW, cropped
            // differently, lies over a HIF/JPG badly), and there may be none
            // yet (the TV joined while zoomed in): one made from it, at the
            // TV's size.
            guard tv.decodePixels > 0, tv.photoID != shown.photoID || tv.imageRAW != shown.raw || tv.image == nil else { return nil }
            return (image, shown, caption)
        }
        tv.dropDetail()
        tv.show(image, photoID: shown.photoID, currentID: model.current.id, caption: caption, raw: shown.raw)
        return nil
    }

    private func setDetails(_ open: Bool) {
        withAnimation(.snappy(duration: 0.3)) { app.detailsOpen = open }
    }

    /// A key's score: the photo on screen, then on to the next if "Next
    /// photo after rating" says so (only from the photo scored). A second
    /// key while the first is still being saved: if the first moves on, it
    /// was typed ahead for the next photo and is ignored; if not (a label,
    /// or the setting off), it's for this photo and follows once the first
    /// is saved.
    private func score(_ action: ScoreAction) {
        let id = model.current.id
        if scoringKey == id {
            if let first = scoringAction, !Self.movesOn(first, nextPhotoAfterRating: app.nextPhotoAfterRating) {
                queuedKey = (id, action)
            }
            return
        }
        scoringKey = id
        scoringAction = action
        Task {
            let done = await app.score(action, photo: id)
            if scoringKey == id {
                scoringKey = nil
                scoringAction = nil
            }
            if done { scored(action, id) }
            if let queued = queuedKey, queued.id == id {
                queuedKey = nil
                // Also if Zen went on meanwhile: the key was pressed before.
                if model.current.id == id { score(queued.action) }
            }
        }
    }

    /// Whether scoring with `action` goes on to the next photo.
    nonisolated static func movesOn(_ action: ScoreAction, nextPhotoAfterRating: Bool) -> Bool {
        action.movesToNextPhoto && nextPhotoAfterRating
    }

    /// "Keep this, reject the rest" (G, or the Reject button's list): then
    /// on to the next burst's first frame when "Next photo after rating" is
    /// on, with a short note of what changed.
    private func rejectRest() {
        let id = model.current.id
        guard !app.rejectingRest else { return }
        Task {
            let n = await app.rejectRest(of: id)
            guard n > 0 else { return }
            let note = n == 1 ? "1 frame rejected" : "\(n) frames rejected"
            noteNumber += 1
            let mine = noteNumber
            rejectedNote = note
            UIAccessibility.post(notification: .announcement, argument: note)
            if app.nextPhotoAfterRating, model.current.id == id, let next = model.burstTarget(forward: true) {
                model.go(to: next)
            }
            try? await Task.sleep(for: .seconds(2.5))
            // A later G's note stays its full time.
            if noteNumber == mine { rejectedNote = nil }
        }
    }

    private func scored(_ action: ScoreAction, _ id: String) {
        if action.movesToNextPhoto, app.nextPhotoAfterRating, model.current.id == id { model.go(by: 1) }
    }

    /// The keyboard and the menu bar's viewer items.
    private var keys: some View {
        let presented = showingSettings || showingHelp || jumping || sharing || app.lastError != nil
        return ViewerKeys(token: "\(model.current.id) \(presented) \(app.detailsOpen) \(app.settings.showFilmstrip) \(app.zen)",
                          perform: perform, isEnabled: isEnabled, isOn: isOn, onMake: { app.viewerKeys = $0 })
            .accessibilityHidden(true)
    }

    private func perform(_ command: ViewerCommand) {
        guard isEnabled(command) else { return }
        switch command {
        case .score(let action): score(action)
        case .step(let n): model.go(by: n)
        case .first: model.go(toShown: 0)
        case .last: model.go(toShown: .max)
        case .burst(let n): if let target = model.burstTarget(forward: n > 0) { model.go(to: target) }
        case .rejectRest: rejectRest()
        case .previousUnrated, .nextUnrated:
            if let i = model.unrated(forward: command == .nextUnrated, { app.score(of: $0).isUnrated }) {
                model.go(to: i)
            }
        case .jump:
            jumpText = ""
            jumping = true
        case .grid: app.closeViewer(at: model.current.id)
        case .toggleDetails: setDetails(!app.detailsOpen)
        case .toggleAFOverlay: app.settings.showAFOverlay.toggle()
        case .toggleFilmstrip: app.settings.showFilmstrip.toggle()
        case .toggleZen: withAnimation(.easeInOut(duration: 0.2)) { app.toggleZen() }
        case .toggleZoom:
            if let player = model.clipPlayer {
                clipBarHidden = false   // the keyboard's way back to it
                app.zenPhotoOnly = false
                player.toggle()
            } else {
                model.toggleZoom()
            }
        case .zoom: model.toggleZoom()
        case .frame(let n): model.clipPlayer?.step(n)
        case .second(let n): model.clipPlayer?.skip(Double(n))
        case .toggleSound: toggleClipSound()
        case .help: showingHelp = true
        }
    }

    private func isEnabled(_ command: ViewerCommand) -> Bool {
        if sharing { return false }
        return switch command {
        // A blocked photo's buttons are off; its keys are quiet too.
        // In Zen nothing rates, as its buttons are gone.
        case .score: !app.zen && app.scoringBlocked(model.current.id) == nil
        case .step(let n): model.canGo(by: n)
        case .first: model.canGoFirst
        case .last: model.canGoLast
        case .burst(let n): model.burstTarget(forward: n > 0) != nil
        case .rejectRest: !app.zen && !app.rejectingRest && app.scoringBlocked(model.current.id) == nil
            && !app.rejectRestTargets(of: model.current.id).isEmpty
        case .frame, .second, .toggleSound: model.clipPlayer != nil
        // Zen hides it, whatever the setting says.
        case .toggleAFOverlay: !app.zen
        case .toggleZen: app.canToggleZen
        default: true
        }
    }

    private func isOn(_ command: ViewerCommand) -> Bool? {
        switch command {
        case .toggleDetails: app.detailsOpen
        case .toggleAFOverlay: app.settings.showAFOverlay
        case .toggleFilmstrip: app.settings.showFilmstrip
        case .toggleZen: app.zen
        default: nil
        }
    }

    /// Zen after a tap on the photo: the controls are gone too. Never with
    /// VoiceOver, which couldn't find them again, nor on a photo that can't
    /// be shown (there's nothing to tap or swipe).
    private var photoOnly: Bool { app.zen && app.zenPhotoOnly && !voiceOver && model.problem == nil }

    /// A tap on the photo: in Zen, the controls (a clip's bar with them) go
    /// or come back; else only a clip's bar does.
    private func tapPhoto() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if app.zen {
                app.zenPhotoOnly.toggle()
                clipBarHidden = false
            } else if model.current.photo.clip != nil {
                clipBarHidden.toggle()
            }
        }
    }

    /// Too narrow for the position pill beside the buttons (an iPhone, an
    /// iPad held upright, a small window): with a burst's place in it, the
    /// row would reach the score pill, or push the filmstrip into a row of
    /// its own. There the pill goes right above them, so the buttons, the
    /// strip and the rating buttons stay where they are. By the width alone:
    /// nothing moves from photo to photo.
    private var narrow: Bool {
        column == nil && !typeSize.isAccessibilitySize && Self.isNarrow(areaWidth)
    }

    /// The row's buttons stop growing here: four of them any bigger would
    /// push the filmstrip into a row of its own on an iPhone on its side, and
    /// the rating buttons up into the exposure pill. The same however it's
    /// held: a menu (Share, TV) keeps its old size when this changes.
    static let largestButtons: DynamicTypeSize = .accessibility1

    nonisolated static func isNarrow(_ width: CGFloat) -> Bool { width > 0 && width < 1000 }

    /// The bottom row as laid out, and what its arrangement depends on.
    private struct MeasuredRow: Equatable {
        var size: CGSize
        var area: CGFloat
        var text: DynamicTypeSize
        var besidePill: Bool

        func isSameArrangement(as other: MeasuredRow) -> Bool {
            area == other.area && text == other.text && besidePill == other.besidePill
        }
    }

    /// The row's height, and the filmstrip's where it's over the row: where
    /// the narrow layout's position pill starts.
    private var positionLift: CGFloat {
        bottomRow.height + 8 + (stripPlace == .above ? Filmstrip.height + 8 : 0)
    }

    private var photoArea: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = model.image {
                ZoomableImage(image: image, photoWidth: model.photoWidth,
                              overlay: app.showAFOverlay ? model.current.metadata.flatMap(AFOverlay.init(metadata:)) : nil,
                              zoom: $model.zoom,
                              zoomReport: $model.zoomReport,
                              zoomedIn: $model.zoomedIn,
                              zoomToggles: model.zoomToggles,
                              perPoint: app.settings.hundredPercentPerPoint,
                              video: model.clipPlayer?.layers ?? [],
                              clip: model.clipPlayer,
                              showsFocus: app.showAFOverlay,
                              onTap: tapPhoto,
                              onNeedFullSize: { model.needFullSize() },
                              onSwipe: { model.go(by: $0) },
                              onSwipeVertical: { up in
                                  if up { setDetails(true) }
                                  else if app.detailsOpen { setDetails(false) }
                                  else { app.closeViewer(at: model.current.id) }
                              },
                              onViewport: { [tv = app.tv, id = model.current.id] rect, jumped in
                                  tv.follow(rect, photoID: id, animated: jumped)
                              })
                    .ignoresSafeArea()
                    .id(model.current.id)
                    .accessibilityIdentifier("viewer.image")
                    .tourTarget(.photo)
            } else if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.white).padding()
            } else if let thumbnail = app.thumbnails.image(for: model.current) {
                // Its thumbnail until the photo is read (scrubbing passes
                // most photos before then).
                Image(uiImage: thumbnail).resizable().scaledToFit()
                    .ignoresSafeArea()
                    .overlay { ProgressView().tint(.white) }
                    .onTapGesture(perform: tapPhoto)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("viewer.thumbnail")
            } else {
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
                    .onTapGesture(perform: tapPhoto)
            }
        }
        .occlusionInsets(column) { occlusion = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            areaWidth = $0
            // A new width (rotation, a resized window): measure afresh (the
            // row does so itself).
            scoreWidest = scoreSize.width
        }
        .onChange(of: typeSize) {
            scoreWidest = scoreSize.width
        }
        .overlay(alignment: .top) {
            // Info top left, exposure top right; stacked when large text
            // won't fit them side by side.
            // The save status's slot is always there (empty while all is
            // saved), so which of these fits never depends on it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) {
                    HStack(alignment: .top, spacing: 6) { infoPill; SaveStatusSlot() }
                    Spacer(minLength: 8)
                    if app.settings.showExposurePill { exposurePill }
                }
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 6) { infoPill; SaveStatusSlot(); Spacer(minLength: 0) }
                    if app.settings.showExposurePill { HStack { Spacer(minLength: 0); exposurePill } }
                }
            }
            .padding(12)
            .padding(occlusion)
        }
        .overlay(alignment: .top) { UnsavedBanner().padding(.top, 56).padding(occlusion) }
        // Low in the middle, clear of the unsaved banner at the top (a write
        // that fails must stay visible).
        .overlay(alignment: .bottom) {
            if let rejectedNote {
                Text(rejectedNote)
                    .font(.footnote)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassEffect()
                    .padding(.bottom, stripPlace == .above ? max(84, 12 + bottomRow.height + 8 + Filmstrip.height + 12) : 84)
                    .padding(.bottom, narrow ? positionHeight + 8 : 0)
                    .transition(.opacity)
                    .accessibilityIdentifier("viewer.rejectedNote")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: rejectedNote)
        .overlay(alignment: rowCorner) {
            // At accessibility text sizes the position pill goes above the
            // buttons, so the row stays clear of the rating side.
            let stacked = typeSize.isAccessibilitySize
            // Four buttons that big don't fit across an iPhone held upright;
            // beside the pill one makes this taller, which an iPhone on its
            // side has no room for.
            let besidePill = stacked && areaWidth < 560
            // In the Duo's column instead, where it shows one.
            let buttons = HStack(spacing: 10) { if column == nil { rowButtons(zen: !besidePill) } }
                .dynamicTypeSize(...Self.largestButtons)
            Group {
                if column != nil {
                    HStack(alignment: .bottom, spacing: 10) {
                        positionPill
                        if ratingsInColumn { ZenButton() }
                    }
                } else if stacked {
                    VStack(alignment: ratingSide == .leading ? .trailing : .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            positionPill
                            if besidePill { ZenButton().dynamicTypeSize(...Self.largestButtons) }
                        }
                        buttons
                    }
                } else if narrow {
                    buttons
                } else {
                    // Bottoms in line with the filmstrip and the score pill.
                    HStack(alignment: .bottom, spacing: 10) {
                        positionPill
                        buttons
                    }
                }
            }
            .onGeometryChange(for: MeasuredRow.self) { [areaWidth, typeSize] in
                MeasuredRow(size: $0.size, area: areaWidth, text: typeSize, besidePill: besidePill)
            } action: { old, new in
                bottomRow = new.size
                // The widest in this arrangement: one from before the screen
                // was turned doesn't count.
                rowWidest = new.isSameArrangement(as: old) ? max(rowWidest, new.size.width) : new.size.width
            }
            .padding(12)
            .padding(occlusion)
            .hiddenInPlace(photoOnly)
        }
        .overlay(alignment: rowCorner) {
            if narrow {
                positionPill
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { positionHeight = $0 }
                    .padding(.bottom, positionLift)
                    .padding(12)
                    .padding(occlusion)
                    // Until the row is measured it would start over the buttons.
                    .hiddenInPlace(photoOnly || bottomRow.height == 0)
            }
        }
        .overlay(alignment: .bottom) { filmstrip.hiddenInPlace(photoOnly) }
        .overlay(alignment: .bottom) { clipBar.hiddenInPlace(photoOnly) }
        .overlay {
            if model.clipPlayer?.isWaiting == true, model.clipPlayer?.problem == nil {
                ProgressView().controlSize(.large).tint(.white)
                    .padding(16).glassEffect(in: .circle)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Loading video")
                    .accessibilityIdentifier("viewer.clipWaiting")
            }
            if let problem = model.clipPlayer?.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .padding(12).glassEffect(in: .rect(cornerRadius: 12))
                    .padding(40)
                    .accessibilityIdentifier("viewer.clipProblem")
            }
        }
        .animation(.snappy(duration: 0.25), value: stripPlace)
        .overlay(alignment: ratingCorner) { ratingStack }
    }

    /// Grid, Details, Share, Zen and TV, under the photo.
    @ViewBuilder private func rowButtons(zen: Bool) -> some View {
        Button("Grid", systemImage: "square.grid.3x3") { app.closeViewer(at: model.current.id) }
            .labelStyle(.iconButton)
            .buttonStyle(.glass)
            .accessibilityIdentifier("viewer.close")
        Button("Details", systemImage: app.detailsOpen ? "info.circle.fill" : "info.circle") {
            setDetails(!app.detailsOpen)
        }
        .labelStyle(.iconButton)
        .buttonStyle(.glass)
        .accessibilityIdentifier("viewer.details")
        .accessibilityValue(app.detailsOpen ? "open" : "closed")
        ShareButton(photo: model.current.photo, folder: model.folder, fs: model.fs, sharing: $sharing,
                    isCurrent: { [model] id in model.current.id == id }, demo: app.isDemo)
        if zen { ZenButton() }
        // Only while a TV is connected: the grid's button says how
        // to connect one, and the row stays as narrow as it was.
        if app.tv.available { TVButton(tv: app.tv) }
    }

    /// The rating buttons over the score pill, with why they're off when they are.
    private var ratingStack: some View {
        VStack(alignment: ratingSide == .leading ? .leading : .trailing, spacing: 10) {
            // Zen: no buttons, so nothing to explain either.
            if !app.zen, let reason = app.scoringBlocked(model.current.id) {
                Text(reason)
                    .font(.caption2)
                    .multilineTextAlignment(ratingSide == .leading ? .leading : .trailing)
                    .frame(maxWidth: 220, alignment: ratingSide == .leading ? .leading : .trailing)
                    .padding(8).glassEffect(in: .rect(cornerRadius: 10))
                    .accessibilityIdentifier("rating.blockedReason")
            }
            if !ratingsInColumn, !app.zen {
                RatingButtons(photoID: model.current.id, rejectRest: rejectRest) { action, id in scored(action, id) }
            }
            if stripPlace == .above {
                // The filmstrip's row runs under the rating buttons.
                Color.clear.frame(width: 1, height: max(0, bottomRow.height + Filmstrip.height + 6 - scoreSize.height))
            }
            ScorePill(photoID: model.current.id)
                .onGeometryChange(for: CGSize.self) { $0.size } action: {
                    scoreSize = $0
                    scoreWidest = max(scoreWidest, $0.width)
                }
                // In Zen only its save badge shows.
                .hiddenInPlace(app.zen)
                // This photo's own save state, over the pill's corner: it
                // never changes the pill's size.
                .overlay(alignment: ratingSide == .leading ? .topTrailing : .topLeading) {
                    Group {
                        if app.zen, !app.showsSaveStatus, app.photoNeedsAttention(model.current.id) {
                            // No badge there, and Zen hides the button that
                            // carries this mark.
                            UnsavedMark()
                        } else {
                            PhotoSaveBadge(photoID: model.current.id)
                        }
                    }
                    .offset(x: ratingSide == .leading ? 6 : -6, y: -6)
                }
        }
        .padding(12)
        .padding(occlusion)
    }

    enum StripPlace { case off, between, above }

    /// Where the filmstrip goes: between the bottom row's buttons and the
    /// score pill when there's room for a useful strip, else (or when
    /// Settings says so) in its own row above them.
    private var stripPlace: StripPlace {
        // Hidden until the row is measured, so it doesn't start in the wrong place.
        guard app.settings.showFilmstrip, areaWidth > 0, rowWidest > 0 else { return .off }
        return Self.stripPlace(above: app.settings.filmstripAbove, width: areaWidth, row: rowWidest, score: scoreWidest)
    }

    /// The narrowest strip that goes between the buttons: about 6 tiles.
    nonisolated static let minStripBetween: CGFloat = 160

    /// The room either side of a strip between the buttons: the same both
    /// ways, so the photo on screen sits in the middle of the screen; at
    /// least a rating button's width on the score side (the buttons are
    /// above the pill).
    nonisolated static func stripSide(row: CGFloat, score: CGFloat) -> CGFloat {
        12 + max(row, score, 50) + 8
    }

    nonisolated static func stripPlace(above: Bool, width: CGFloat, row: CGFloat, score: CGFloat) -> StripPlace {
        if above { return .above }
        return width - 2 * stripSide(row: row, score: score) >= minStripBetween ? .between : .above
    }

    @ViewBuilder private var filmstrip: some View {
        let place = stripPlace
        if place != .off {
            let side = place == .above ? 12 : Self.stripSide(row: rowWidest, score: scoreWidest)
            Filmstrip(model: model)
                .padding(.horizontal, side)
                // Between: its bottom in line with the buttons' and pills'. Above: over the whole row.
                .padding(.bottom, place == .above ? 12 + bottomRow.height + 8 : 12)
                .padding(occlusion)
                .transition(.opacity)
        }
    }

    /// A clip's controls, over the filmstrip, beside the lowest rating button.
    @ViewBuilder private var clipBar: some View {
        if let player = model.clipPlayer, player.problem == nil, !clipBarHidden || voiceOver {
            let below: CGFloat = switch stripPlace {
            case .above: 12 + bottomRow.height + 8 + Filmstrip.height + 14
            case .between: 12 + Filmstrip.height + 20
            case .off: 12 + max(bottomRow.height, scoreSize.height) + 14
            }
            // Clear of the rating buttons; in the middle where there's room.
            let buttons: CGFloat = ratingsInColumn ? 12 : 12 + 52 + 8
            ClipBar(player: player, toggleSound: toggleClipSound)
                .padding(ratingSide == .leading ? .leading : .trailing, buttons)
                .padding(ratingSide == .leading ? .trailing : .leading, areaWidth > 700 ? buttons : 12)
                // Over the narrow layout's position pill.
                .padding(.bottom, below + (narrow ? positionHeight + 4 : 0))
                .padding(occlusion)
                .transition(.opacity)
        }
    }

    /// What of the clip is on screen: its proxy or the full video.
    private var clipType: String? {
        guard let clip = model.current.photo.clip else { return nil }
        let player = model.clipPlayer
        let full = player?.showsFull ?? (clip.proxy == nil)
        return (full ? Self.typeName(clip.main.name) : "Proxy")
            + (player.map { $0.wantsFull && !$0.showsFull } == true ? " · loading full video…" : "")
    }

    private var infoPill: some View {
        let photo = model.current
        // What's on screen (a lone ARW first shows the JPEG inside it).
        let type = clipType ?? (model.showsRAW ? "RAW" : standardName)
            + (model.rawLoading ? " · decoding RAW…" : "")
        let zoom = model.zoom > 0 ? " · \(Int((model.zoom * 100).rounded()))%" : ""
        return Text("\(app.shownName(photo.photo)) · \(type)\(zoom)")
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassEffect()
            .accessibilityIdentifier("viewer.info")
            .hiddenInPlace(app.zen)
    }

    @ViewBuilder private var exposurePill: some View {
        // A clip shows its format there: its exposure can change as it plays.
        let clip = model.current.clip.map(ClipText.format)
        if let text = clip ?? model.current.metadata.flatMap({ Self.exposureText($0.exposure) }), !text.isEmpty {
            Text(text)
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassEffect()
                .accessibilityIdentifier("viewer.exposure")
                .hiddenInPlace(app.zen)
        }
    }

    /// The place among the shown photos; with a filter on, its icon (struck
    /// through when this photo no longer matches it).
    private var positionPill: some View {
        let place = model.shownPlace
        let filtered = app.filter.isActive
        let burst = model.burstPlace
        return HStack(spacing: 5) {
            Text("\((place.position + (place.isShown ? 1 : 0)).formatted()) / \(place.count.formatted())"
                 + (burst.map { " · burst \($0.frame)/\($0.count)" } ?? ""))
            if filtered {
                Image(systemName: place.isShown ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle")
                    .imageScale(.small)
                    .foregroundStyle(place.isShown ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .overlay {
                        if !place.isShown { Rectangle().frame(height: 1.5).rotationEffect(.degrees(-40)).foregroundStyle(.secondary) }
                    }
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.positionText(place, filtered: filtered) + (burst.map { ", burst frame \($0.frame) of \($0.count)" } ?? ""))
        .accessibilityIdentifier("viewer.position")
    }

    /// `12 / 340`, plus whether a filter is on and the photo still matches.
    static func positionText(_ place: (position: Int, count: Int, isShown: Bool), filtered: Bool) -> String {
        let n = "\(place.position + (place.isShown ? 1 : 0)) / \(place.count)"
        guard filtered else { return n }
        return n + (place.isShown ? ", filtered" : ", not in the filter")
    }

    nonisolated static func typeName(_ name: String) -> String {
        let ext = name.split(separator: ".").last.map { $0.uppercased() } ?? ""
        return ["HIF", "HEIF", "HEIC"].contains(ext) ? "HIF" : ext == "JPEG" ? "JPG" : ext
    }

    /// Shutter · aperture · ISO, e.g. `1/250 · f/4 · ISO 200`.
    static func exposureText(_ e: Exposure) -> String? {
        var parts: [String] = []
        if let t = e.exposureTime, let v = t.value, v > 0 {
            parts.append(v >= 1 ? "\(v.formatted(.number.precision(.fractionLength(0 ... 1))))s" : "1/\(Int((1 / v).rounded()))")
        }
        if let f = e.fNumber { parts.append("f/\(f.formatted(.number.precision(.fractionLength(0 ... 1))))") }
        if let iso = e.iso { parts.append("ISO \(iso)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// UIScrollView-based zoom and pan. Fit by default; double tap toggles fit
/// and 100% at the tapped point; pinch, or ⌘-scroll on a trackpad or
/// mouse, zooms; horizontal swipes navigate only at fit.
struct ZoomableImage: UIViewRepresentable {
    var image: CGImage
    /// The photo's full width in pixels, upright; 0 when unknown (then the
    /// decoded image's width stands in).
    var photoWidth: CGFloat
    /// AF overlay in upright unit coordinates; drawn on the image so it
    /// follows zoom and pan.
    var overlay: AFOverlay?
    @Binding var zoom: Double
    /// `zoom` with the photo width it's measured by, set with each report.
    @Binding var zoomReport: ViewerModel.ZoomReport
    /// Past fit (swipes wait).
    @Binding var zoomedIn: Bool
    /// Each bump toggles Fit ↔ 100% around the middle of the screen.
    var zoomToggles = 0
    /// 100% is one photo pixel per point (else per screen pixel).
    var perPoint = false
    /// A video clip's layers over its picture, back to front.
    var video: [AVPlayerLayer] = []
    /// The clip playing in them: its focus frame is drawn as it plays.
    var clip: ClipPlayer?
    var showsFocus = false
    /// A tap that isn't the first of two.
    var onTap: () -> Void = {}
    var onNeedFullSize: () -> Void
    var onSwipe: (Int) -> Void
    /// Up (true) or down at fit.
    var onSwipeVertical: (Bool) -> Void = { _ in }
    /// The part of the photo on screen, in unit coordinates (nil: at fit),
    /// and whether it jumped there (a double tap) rather than followed a
    /// finger: for a TV showing the photo too.
    var onViewport: (CGRect?, Bool) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = LayoutScrollView()
        scroll.onLayout = { [weak coordinator = context.coordinator] in coordinator?.boundsChanged($0) }
        scroll.delegate = context.coordinator
        scroll.backgroundColor = .black
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.addSubview(context.coordinator.imageView)
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        single.require(toFail: double)
        scroll.addGestureRecognizer(single)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right, .up, .down] {
            let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
            swipe.direction = direction
            scroll.addGestureRecognizer(swipe)
        }
        // ⌘-scroll zooms: scroll events only (no touches), and only begins
        // while ⌘ is down; plain scrolling still pans.
        let scrollZoom = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.scrollZoom(_:)))
        scrollZoom.allowedScrollTypesMask = .all
        scrollZoom.allowedTouchTypes = []
        scrollZoom.delegate = context.coordinator
        scroll.addGestureRecognizer(scrollZoom)
        return scroll
    }

    /// The zoom scale at which one photo pixel covers one screen pixel (or
    /// one point, `perPoint`), for an image view `viewWidth` points wide
    /// unzoomed showing a photo `pixelsAcross` pixels wide.
    static func hundredPercentScale(pixelsAcross: CGFloat, viewWidth: CGFloat, screenScale: CGFloat,
                                    perPoint: Bool) -> CGFloat {
        pixelsAcross / ((perPoint ? 1 : screenScale) * max(viewWidth, 1))
    }

    /// Whether two sizes have the same shape, within 1% (a downsampled decode
    /// rounds its sides).
    static func sameAspect(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        return abs((a.width / a.height) / (b.width / b.height) - 1) < 0.01
    }

    /// The part of an image `size` big that `visible` (the scroll view's
    /// bounds in the image's coordinates) shows, in unit coordinates.
    static func unitRect(_ visible: CGRect, of size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0 else { return nil }
        let unit = CGRect(x: visible.minX / size.width, y: visible.minY / size.height,
                          width: visible.width / size.width, height: visible.height / size.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return unit.isNull || unit.isEmpty ? nil : unit
    }

    /// ⌘-scroll: scrolling up (content moving down, `dy` > 0) zooms in,
    /// e^(dy/250): about 2× per 175 points, kept within `range`.
    static func scrollZoomScale(_ current: CGFloat, dy: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, current * exp(dy / 250)))
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.set(image, in: scroll)
        context.coordinator.setVideo(video)
        context.coordinator.follow(clip, focus: showsFocus)
        context.coordinator.drawOverlay(scale: scroll.zoomScale)
        if context.coordinator.perPoint != perPoint || context.coordinator.photoWidth != photoWidth {
            // 100% moved (its mode, or the RAW came in): new limits, the zoom reported again.
            context.coordinator.perPoint = perPoint
            context.coordinator.photoWidth = photoWidth
            context.coordinator.layout(scroll, resetZoom: false)
        }
        if context.coordinator.zoomToggles != zoomToggles {
            context.coordinator.zoomToggles = zoomToggles
            context.coordinator.toggleZoom(scroll, at: nil)
        }
    }

    /// Tells the coordinator when its size changes (rotation, window resize).
    final class LayoutScrollView: UIScrollView {
        var onLayout: ((UIScrollView) -> Void)?
        /// With ⌘ down the scroll view doesn't pan: a trackpad or wheel
        /// scroll is the ⌘-scroll zoom's.
        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g === panGestureRecognizer, g.modifierFlags.contains(.command) { return false }
            return super.gestureRecognizerShouldBegin(g)
        }
        private var lastSize: CGSize = .zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.size != lastSize {
                lastSize = bounds.size
                onLayout?(self)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomableImage
        let imageView = UIImageView()
        private var shown: CGImage?
        private let overlayLayer = CAShapeLayer()
        private let pointsLayer = CAShapeLayer()
        private var drawn: (AFOverlay?, CGSize, CGFloat)?

        /// Focus frame with corner brackets and AF points, sized for the
        /// screen whatever the zoom.
        func drawOverlay(scale: CGFloat) {
            if overlayLayer.superlayer == nil {
                for layer in [overlayLayer, pointsLayer] {
                    layer.strokeColor = UIColor.systemYellow.cgColor
                    layer.lineJoin = .miter
                    layer.zPosition = 1   // over a clip's video
                    imageView.layer.addSublayer(layer)
                }
                overlayLayer.fillColor = nil
                pointsLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.45).cgColor
                imageView.isAccessibilityElement = false
            }
            let size = imageView.bounds.size
            let overlay = clip == nil ? parent.overlay : clipFocus
            guard drawn.map({ $0.0 != overlay || $0.1 != size || $0.2 != scale }) ?? true else { return }
            drawn = (overlay, size, scale)
            let s = max(scale, 0.0001)
            let frame = CGMutablePath(), points = CGMutablePath()
            if let overlay {
                if let f = overlay.focusFrame {
                    let r = CGRect(x: f.x * size.width, y: f.y * size.height, width: f.width * size.width, height: f.height * size.height)
                    frame.addRect(r)
                    let arm = min(r.width, r.height) * 0.25 + 6 / s
                    let g = 3 / s
                    for (corner, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                                             (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
                        let c = CGPoint(x: corner.x - dx * g, y: corner.y - dy * g)
                        frame.move(to: CGPoint(x: c.x + dx * arm, y: c.y))
                        frame.addLine(to: c)
                        frame.addLine(to: CGPoint(x: c.x, y: c.y + dy * arm))
                    }
                }
                let radius = 5 / s
                for p in overlay.points {
                    let c = CGPoint(x: p.x * size.width, y: p.y * size.height)
                    points.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
                }
            }
            overlayLayer.path = frame
            pointsLayer.path = points
            overlayLayer.lineWidth = 2 / s
            pointsLayer.lineWidth = 1.5 / s
            imageView.accessibilityIdentifier = "viewer.afOverlay"
            imageView.accessibilityValue = "\(overlay?.points.count ?? 0) points, frame \(overlay?.focusFrame == nil ? "no" : "yes")"
        }

        /// The parent's `zoomToggles` already acted on.
        var zoomToggles: Int
        /// The 100% mode and photo width the zoom limits were set for.
        var perPoint: Bool
        var photoWidth: CGFloat
        /// The ⌘-scroll's translation already applied.
        private var scrollZoomApplied: CGFloat = 0

        init(_ parent: ZoomableImage) {
            self.parent = parent
            zoomToggles = parent.zoomToggles
            perPoint = parent.perPoint
            photoWidth = parent.photoWidth
        }

        /// Photo pixels across the image view's (unzoomed) width.
        private var pixelsAcross: CGFloat {
            parent.photoWidth > 0 ? parent.photoWidth : CGFloat(shown?.width ?? 1)
        }

        func set(_ image: CGImage, in scroll: UIScrollView) {
            guard image !== shown else { return }
            let size = CGSize(width: image.width, height: image.height)
            let relayout = shown == nil || !ZoomableImage.sameAspect(size, imageView.bounds.size)
            shown = image
            imageView.image = UIImage(cgImage: image)
            if relayout {
                lastViewport = nil
                // Laid out at the decoded size, back at fit. A later decode of
                // the same shape (the full-size one) only swaps the pixels,
                // keeping zoom and position; one of another shape (a cropped
                // HIF/JPG and its RAW) starts over.
                scroll.zoomScale = 1
                imageView.frame = CGRect(origin: .zero, size: size)
                scroll.contentSize = size
                layout(scroll, resetZoom: true)
            }
        }

        private weak var clip: ClipPlayer?
        private var clipFocus: AFOverlay?

        /// Draws `player`'s focus frame as it plays.
        func follow(_ player: ClipPlayer?, focus: Bool) {
            if player !== clip {
                clip?.onFocus = nil
                clip = player
                clipFocus = nil
                player?.onFocus = { [weak self] overlay in
                    guard let self, let scroll = self.imageView.superview as? UIScrollView else { return }
                    self.clipFocus = overlay
                    self.drawOverlay(scale: scroll.zoomScale)
                }
            }
            player?.wantsFocus = focus
        }

        private var video: [AVPlayerLayer] = []

        /// Puts the clip's video over its picture, zooming with it.
        func setVideo(_ layers: [AVPlayerLayer]) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !layers.elementsEqual(video, by: ===) {
                for old in video where !layers.contains(where: { $0 === old }) { old.removeFromSuperlayer() }
                // Back to front; one already there stays where it is.
                for layer in layers where layer.superlayer !== imageView.layer { imageView.layer.addSublayer(layer) }
                video = layers
            }
            for layer in layers where layer.frame != imageView.bounds { layer.frame = imageView.bounds }
            CATransaction.commit()
        }

        @objc func tap(_ g: UITapGestureRecognizer) { parent.onTap() }

        func boundsChanged(_ scroll: UIScrollView) {
            layout(scroll, resetZoom: scroll.zoomScale <= scroll.minimumZoomScale * 1.05)
        }

        /// The zoom scale at which one photo pixel covers one screen pixel
        /// (or one point, with "100% is" per point).
        private func hundredPercent(_ scroll: UIScrollView) -> CGFloat {
            ZoomableImage.hundredPercentScale(pixelsAcross: pixelsAcross, viewWidth: imageView.bounds.width,
                                              screenScale: scroll.window?.screen.scale ?? 3, perPoint: perPoint)
        }

        func layout(_ scroll: UIScrollView, resetZoom: Bool) {
            guard shown != nil, scroll.bounds.width > 0 else { return }
            let fit = min(scroll.bounds.width / imageView.bounds.width, scroll.bounds.height / imageView.bounds.height)
            scroll.minimumZoomScale = fit
            scroll.maximumZoomScale = max(fit, 4 * hundredPercent(scroll))
            if resetZoom {
                scroll.zoomScale = fit
            } else if scroll.zoomScale > scroll.maximumZoomScale {
                scroll.zoomScale = scroll.maximumZoomScale  // the limit came down ("100% is" changed)
            }
            center(scroll)
            report(scroll)
            reportViewport(scroll)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scroll: UIScrollView) {
            center(scroll)
            report(scroll)
            drawOverlay(scale: scroll.zoomScale)
            reportViewport(scroll)
            if scroll.zoomScale > scroll.minimumZoomScale * 1.05 { parent.onNeedFullSize() }
        }

        func scrollViewDidScroll(_ scroll: UIScrollView) { reportViewport(scroll) }

        /// The viewport last reported (`nil` inside: at fit).
        private var lastViewport: CGRect??
        /// A ⌘-scroll zoom is under way (it zooms without a finger down).
        private var scrollZooming = false

        /// What's on screen, for the TV: only when it changed. Near fit
        /// counts as fit (as for swipes), so a bounce at fit stays still.
        private func reportViewport(_ scroll: UIScrollView) {
            guard shown != nil else { return }
            let rect = scroll.zoomScale <= scroll.minimumZoomScale * 1.05 ? nil
                : ZoomableImage.unitRect(scroll.convert(scroll.bounds, to: imageView), of: imageView.bounds.size)
            guard lastViewport != .some(rect) else { return }
            let following = scroll.isTracking || scroll.isZooming || scroll.isDecelerating || scrollZooming
            // A first report (a new photo, or a new shape) is no jump either.
            let first = lastViewport == nil
            lastViewport = .some(rect)
            parent.onViewport(rect, !following && !first)
        }

        private func center(_ scroll: UIScrollView) {
            let content = imageView.frame.size
            scroll.contentInset = UIEdgeInsets(top: max(0, (scroll.bounds.height - content.height) / 2),
                                               left: max(0, (scroll.bounds.width - content.width) / 2),
                                               bottom: 0, right: 0)
        }

        /// Zoom as a share of 100%.
        private func report(_ scroll: UIScrollView) {
            let zoom = Double(scroll.zoomScale / hundredPercent(scroll))
            parent.zoom = zoom
            parent.zoomReport = ViewerModel.ZoomReport(zoom: zoom, width: pixelsAcross)
            let past = scroll.zoomScale > scroll.minimumZoomScale * 1.05
            if parent.zoomedIn != past { parent.zoomedIn = past }
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            toggleZoom(scroll, at: g.location(in: imageView))
        }

        /// Fit ↔ 100% at `point` in the image (nil: the middle of the screen).
        func toggleZoom(_ scroll: UIScrollView, at point: CGPoint?) {
            guard shown != nil else { return }
            if scroll.zoomScale > scroll.minimumZoomScale * 1.05 {
                scroll.setZoomScale(scroll.minimumZoomScale, animated: true)
            } else {
                let target = max(hundredPercent(scroll), scroll.minimumZoomScale)
                let middle = CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY)
                let point = point ?? scroll.convert(middle, to: imageView)
                let size = CGSize(width: scroll.bounds.width / target, height: scroll.bounds.height / target)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                       width: size.width, height: size.height), animated: true)
            }
        }

        /// Only the ⌘-scroll recognizer has this delegate: it begins only
        /// with ⌘ down.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            g.modifierFlags.contains(.command) && shown != nil
        }

        /// ⌘-scroll: zooms about the pointer, through the scroll view's own
        /// zoom (so the 100% and RAW rules apply as for a pinch). The scroll
        /// view's pan sits out meanwhile, so the photo doesn't also move.
        @objc func scrollZoom(_ g: UIPanGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            switch g.state {
            case .began:
                scrollZoomApplied = 0
                scrollZooming = true
                scroll.panGestureRecognizer.isEnabled = false
            case .changed:
                let dy = g.translation(in: scroll).y
                let range = scroll.minimumZoomScale ... scroll.maximumZoomScale
                let target = ZoomableImage.scrollZoomScale(scroll.zoomScale, dy: dy - scrollZoomApplied, range: range)
                // Tiny steps add up until they move the zoom by 0.1 %.
                guard abs(target / scroll.zoomScale - 1) > 0.001 else { return }
                scrollZoomApplied = dy
                let anchor = g.location(in: imageView)
                let onScreen = CGPoint(x: g.location(in: scroll).x - scroll.contentOffset.x,
                                       y: g.location(in: scroll).y - scroll.contentOffset.y)
                scroll.setZoomScale(target, animated: false)
                let inset = scroll.contentInset
                let maxX = max(-inset.left, scroll.contentSize.width - scroll.bounds.width + inset.right)
                let maxY = max(-inset.top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
                scroll.contentOffset = CGPoint(x: min(maxX, max(-inset.left, anchor.x * target - onScreen.x)),
                                               y: min(maxY, max(-inset.top, anchor.y * target - onScreen.y)))
            default:
                scrollZooming = false
                scroll.panGestureRecognizer.isEnabled = true
            }
        }

        @objc func swipe(_ g: UISwipeGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView, scroll.zoomScale <= scroll.minimumZoomScale * 1.05 else { return }
            switch g.direction {
            case .left: parent.onSwipe(1)
            case .right: parent.onSwipe(-1)
            case .up: parent.onSwipeVertical(true)
            default: parent.onSwipeVertical(false)
            }
        }
    }
}

/// The red ! on a photo whose score needs the user.
struct UnsavedMark: View {
    var body: some View {
        Text("!").font(.caption.bold()).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(.red, in: .circle)
            .accessibilityIdentifier("rating.unsaved")
    }
}

/// Label · Star · Reject on the thumb edge (which ones and their order is
/// a setting): a tap sets the default; a long press opens the value list.
/// On a rejected photo Reject is Unreject.
struct RatingButtons: View {
    @Environment(WindowModel.self) private var app
    var photoID: String
    /// "Reject N other frames" on a burst frame (the viewer moves on after).
    var rejectRest: () -> Void = {}
    /// Called after a successful change, with the photo it was for.
    var didScore: (ScoreAction, String) -> Void

    var body: some View {
        let blocked = app.scoringBlocked(photoID)
        let buttons = app.settings.ratingButtons
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                ForEach(buttons, id: \.self) { button in
                    // The unsaved mark rides on the top button, whichever it is.
                    let marked = button == buttons.first && app.photoNeedsAttention(photoID)
                    Group {
                        switch button {
                        case .label: labelButton
                        case .star: starButton
                        case .reject: rejectButton
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if marked {
                            UnsavedMark()
                        }
                    }
                }
            }
        }
        .disabled(blocked != nil)
        .opacity(blocked != nil ? 0.4 : 1)
        // Icons in fixed 52 pt circles: they don't grow past this.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var labelButton: some View {
        Menu {
            RatingMenus.label(app, act: act)
        } label: {
            Circle().fill(Tile.color(app.defaultLabel)).frame(width: 26, height: 26)
                .frame(width: 52, height: 52)
        } primaryAction: {
            act(.labelTap(default: app.defaultLabel))
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Label \(SidecarFields.labelName(app.defaultLabel))")
        .accessibilityIdentifier("rating.label")
        .tourTarget(.labelButton)
    }

    private var starButton: some View {
        Menu {
            RatingMenus.star(app, act: act)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "star.fill").font(.title2).foregroundStyle(.yellow)
                    .frame(width: 52, height: 52)
                Text("\(app.defaultRating.stars)").font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.trailing, 9).padding(.bottom, 8)
            }
        } primaryAction: {
            act(.starTap(default: app.defaultRating))
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Star, \(app.defaultRating.stars)")
        .accessibilityIdentifier("rating.star")
        .tourTarget(.starButton)
    }

    // The same slot either way, so the bar doesn't move. Like the other
    // buttons it shows what a tap sets: on a rejected photo that's
    // unrated, a thin empty star.
    @ViewBuilder private var rejectButton: some View {
        let rejected = app.currentScore(photoID).isRejected
        let rest = app.rejectRestTargets(of: photoID).count
        let label = Group {
            if rejected {
                Image(systemName: "star").font(.title2.weight(.light)).foregroundStyle(.white)
            } else {
                Image(systemName: "xmark").font(.title2.bold()).foregroundStyle(.red)
            }
        }
        .frame(width: 52, height: 52)
        Group {
            if rest > 0 {
                // On a burst frame, holding it offers the rest of the burst,
                // saying exactly what it will do (there's no undo).
                Menu {
                    RatingMenus.reject(rejected: rejected, rest: rest, act: act, rejectRest: rejectRest)
                } label: { label } primaryAction: {
                    act(rejected ? .unreject : .rejectTap)
                }
            } else {
                Button { act(rejected ? .unreject : .rejectTap) } label: { label }
            }
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(rejected ? "Unreject" : "Reject")
        .accessibilityIdentifier("rating.reject")
        .tourTarget(.rejectButton)
    }

    private func act(_ action: ScoreAction) {
        let id = photoID
        Task {
            if await app.score(action, photo: id) { didScore(action, id) }
        }
    }
}

/// The rating buttons' lists (held, or dragged through), beside the Duo's
/// column or in it: the values for this photo, and what a tap sets.
enum RatingMenus {
    @MainActor @ViewBuilder
    static func label(_ app: WindowModel, act: @escaping (ScoreAction) -> Void) -> some View {
        Section("Label") {
            ForEach(ColorLabel.allCases, id: \.self) { c in
                Button(SidecarFields.labelName(c)) { act(.setLabel(c)) }
            }
            Button("None") { act(.setLabel(nil)) }
        }
        Section("Tap sets") {
            ForEach(ColorLabel.allCases, id: \.self) { c in
                Button(SidecarFields.labelName(c), systemImage: app.defaultLabel == c ? "pin.fill" : "pin") {
                    app.defaultLabel = c
                }
            }
        }
    }

    @MainActor @ViewBuilder
    static func star(_ app: WindowModel, act: @escaping (ScoreAction) -> Void) -> some View {
        Section("Rating") {
            ForEach((1 ... 5).reversed(), id: \.self) { n in
                Button(String(repeating: "★", count: n)) { act(.setRating(Rating(n)!)) }
            }
            Button("Clear") { act(.clearRating) }
        }
        Section("Tap sets") {
            ForEach((1 ... 5).reversed(), id: \.self) { n in
                Button("\(n)★", systemImage: app.defaultRating.stars == n ? "pin.fill" : "pin") {
                    app.defaultRating = Rating(n)!
                }
            }
        }
    }

    /// On a burst frame: also the rest of the burst, saying exactly what it
    /// will do (there's no undo).
    @MainActor @ViewBuilder
    static func reject(rejected: Bool, rest: Int, act: @escaping (ScoreAction) -> Void,
                       rejectRest: @escaping () -> Void) -> some View {
        Button(rejected ? "Unreject" : "Reject", systemImage: rejected ? "star" : "xmark") {
            act(rejected ? .unreject : .rejectTap)
        }
        Button(rest == 1 ? "Reject 1 other frame" : "Reject \(rest) other frames", systemImage: "rectangle.stack.badge.minus",
               role: .destructive) { rejectRest() }
            .accessibilityIdentifier("rating.rejectRest")
    }
}

/// One rating button as an item in the iPhone Duo's column ("In the
/// column" in Settings): drawn by the system from its icon and title. A
/// tap sets as the buttons beside the column do; holding opens the same
/// list (the system's menu: no drag onto a pin, so "Tap sets" is a section
/// of its own). The label's colour is its tint; the default stars, or the
/// unsaved "!", its badge.
struct ColumnRatingButton: View {
    @Environment(WindowModel.self) private var app
    var button: RatingButton
    var photoID: String
    /// The top button carries the unsaved mark.
    var marked: Bool
    var rejectRest: () -> Void = {}
    var didScore: (ScoreAction, String) -> Void

    var body: some View {
        Group {
            switch button {
            case .label: labelItem
            case .star: starItem
            case .reject: rejectItem
            }
        }
        .disabled(app.scoringBlocked(photoID) != nil)
    }

    private var labelItem: some View {
        let name = SidecarFields.labelName(app.defaultLabel)
        return Menu {
            RatingMenus.label(app, act: act)
        } label: {
            Label("Label \(name)", systemImage: "circle.fill")
        } primaryAction: {
            act(.labelTap(default: app.defaultLabel))
        }
        .tint(Tile.color(app.defaultLabel))
        .badge(marked ? Text("!") : nil)
        .accessibilityLabel("Label \(name)")
        .accessibilityIdentifier("rating.label")
        .accessibilityValue(marked ? "unsaved" : "")
    }

    private var starItem: some View {
        Menu {
            RatingMenus.star(app, act: act)
        } label: {
            Label("Star, \(app.defaultRating.stars)", systemImage: "star.fill")
        } primaryAction: {
            act(.starTap(default: app.defaultRating))
        }
        .tint(.yellow)
        .badge(marked ? Text("!") : Text("\(app.defaultRating.stars)"))
        .accessibilityLabel("Star, \(app.defaultRating.stars)")
        .accessibilityIdentifier("rating.star")
        .accessibilityValue(marked ? "unsaved" : "")
    }

    /// Like the button beside the column: shows what a tap sets (on a
    /// rejected photo, Unreject).
    @ViewBuilder private var rejectItem: some View {
        let rejected = app.currentScore(photoID).isRejected
        let rest = app.rejectRestTargets(of: photoID).count
        let title = rejected ? "Unreject" : "Reject"
        let symbol = rejected ? "star" : "xmark"
        Group {
            if rest > 0 {
                Menu {
                    RatingMenus.reject(rejected: rejected, rest: rest, act: act, rejectRest: rejectRest)
                } label: {
                    Label(title, systemImage: symbol)
                } primaryAction: {
                    act(rejected ? .unreject : .rejectTap)
                }
            } else {
                Button(title, systemImage: symbol) { act(rejected ? .unreject : .rejectTap) }
            }
        }
        .tint(rejected ? nil : .red)
        .badge(marked ? Text("!") : nil)
        .accessibilityLabel(title)
        .accessibilityIdentifier("rating.reject")
        .accessibilityValue(marked ? "unsaved" : "")
    }

    /// The same path as the buttons beside the column (the sidecar write queue via `score`).
    private func act(_ action: ScoreAction) {
        let id = photoID
        Task {
            if await app.score(action, photo: id) { didScore(action, id) }
        }
    }
}

/// What the photo has now (the buttons show what a tap would set).
struct ScorePill: View {
    @Environment(WindowModel.self) private var app
    var photoID: String

    var body: some View {
        let score = app.currentScore(photoID)
        HStack(spacing: 6) {
            if score.isRejected {
                // Just the word: the ✕ is the Reject button's, and on a
                // rejected photo that button is Unreject.
                Text("Rejected").foregroundStyle(.red)
            } else if score.rating.stars > 0 {
                Text(String(repeating: "★", count: score.rating.stars)).foregroundStyle(.yellow)
            } else {
                Text("Unrated").foregroundStyle(.secondary)
            }
            if let label = score.label {
                Circle().fill(Tile.color(label)).frame(width: 10, height: 10)
            }
        }
        .font(.caption)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Tile.accessibilityText(score: score))
        .accessibilityIdentifier("score.pill")
    }
}

/// Persistent while something has gone wrong with saving (`unsavedBanner`):
/// amber while PhotoX tries again by itself, red when it needs the user;
/// never a transient toast, and never for scores that are just saving.
/// Tapping it lists the photos and what each needs.
struct UnsavedBanner: View {
    @Environment(WindowModel.self) private var app
    @State private var showing = false

    var body: some View {
        if case .shoot = app.screen, let banner = app.unsavedBanner {
            Button { showing = true } label: {
                HStack(spacing: 8) {
                    SaveGlyph(state: banner.state)
                    Text(banner.text)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .font(.footnote)
                .padding(.horizontal, 12).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive())
            .accessibilityIdentifier("banner.unsaved")
            .accessibilityValue(banner.state == .needsYou ? "needs you" : "waiting")
            .sheet(isPresented: $showing) { UnsavedList().appTextSize() }
        }
    }
}

/// Every photo whose score isn't on disk, with the choice it needs.
struct UnsavedList: View {
    @Environment(WindowModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Which list's "Discard them all" waits for its confirmation.
    @State private var confirmingDiscard: EarlierList?
    /// The photo whose only-copy leftover Discard is asking about.
    @State private var confirmingOnlyCopy: String?

    /// The lists of earlier changes that can be discarded all at once.
    enum EarlierList { case stray, unidentified }

    var body: some View {
        NavigationStack {
            List {
                if case .shoot(let shoot) = app.screen {
                    let ids = shoot.statuses.keys.sorted()
                    ForEach(ids, id: \.self) { id in
                        if let status = shoot.statuses[id] { row(id: id, status: status, shoot: shoot) }
                    }
                    if !shoot.strayChanges.isEmpty {
                        Section {
                            Text("\(shoot.strayChanges.count) unsaved change(s) from earlier belong to photos that are gone from this folder or have changed (for example, another photo now has the same name). They won’t be written.")
                                .font(.footnote)
                            ForEach(shoot.strayChanges, id: \.location) { earlierRow($0) }
                            discardAllButton(.stray)
                        }
                    }
                    if !shoot.waitingForUnreadable.isEmpty {
                        Section {
                            Text("\(shoot.waitingForUnreadable.count) unsaved change(s) from earlier wait for a sidecar that can’t be read. They stay on this device until it can be read (open the folder again then), unless you discard them.")
                                .font(.footnote)
                            ForEach(shoot.waitingForUnreadable, id: \.location) { earlierRow($0) }
                        }
                    }
                    if !shoot.unidentifiedChanges.isEmpty {
                        Section {
                            Text("\(shoot.unidentifiedChanges.count) unsaved change(s) from earlier can’t be matched to their photo for certain (its file or capture time couldn’t be read, now or when the change was made). The file may have changed or be another photo, so they aren’t written. If a photo should keep one of these scores, discard the change and score the photo again.")
                                .font(.footnote)
                            ForEach(shoot.unidentifiedChanges, id: \.location) { earlierRow($0) }
                            discardAllButton(.unidentified)
                        }
                    }
                }
            }
            .navigationTitle("Unsaved scores")
            .modifier(ScoringErrorAlert())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetBarButton(title: "Done", systemImage: "checkmark") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    // Never dropped from the closed Duo's sheet column.
                    SheetBarButton(title: "Retry all", systemImage: "arrow.clockwise") { app.retryUnsaved() }
                        .accessibilityIdentifier("banner.retry")
                }
            }
        }
    }

    /// A list's "Discard them all": asks first, from the button itself (on
    /// iPad the question points at it).
    private func discardAllButton(_ list: EarlierList) -> some View {
        Button("Discard them all", role: .destructive) { confirmingDiscard = list }
            .accessibilityIdentifier("unsaved.earlier.discardAll.\(list == .stray ? "stray" : "unidentified")")
            .confirmationDialog(discardTitle(list), isPresented: Binding(
                get: { confirmingDiscard == list }, set: { if !$0 { confirmingDiscard = nil } }
            ), titleVisibility: .visible) {
                Button("Discard them all", role: .destructive) {
                    switch list {
                    case .stray: app.discardStrayChanges()
                    case .unidentified: app.discardUnidentifiedChanges()
                    }
                }
                .accessibilityIdentifier("unsaved.earlier.discardAll.confirm")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They’re never written to the photos, and this can’t be undone.")
            }
    }

    /// "Discard N unsaved scores?" for `list`.
    private func discardTitle(_ list: EarlierList) -> String {
        guard case .shoot(let shoot) = app.screen else { return "" }
        let count = list == .stray ? shoot.strayChanges.count : shoot.unidentifiedChanges.count
        return "Discard \(count) unsaved \(count == 1 ? "score" : "scores")?"
    }

    /// An earlier session's change left for the user: its photo's name,
    /// the score it would set, and Discard for it alone.
    private func earlierRow(_ record: PendingScore) -> some View {
        let name = app.shownName(at: record.location)
        return HStack {
            Text("\(name): \(Tile.accessibilityText(score: record.intent.applied(to: record.baseline).score))")
                .font(.footnote)
            Spacer()
            Button("Discard", role: .destructive) { app.discardEarlierChange(record) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("unsaved.earlier.discard.\(name)")
        }
        .accessibilityIdentifier("unsaved.earlier.\(name)")
    }

    /// A row's first line, led by its state's glyph (as on the banner).
    private func glyphLabel(_ text: String, _ state: SaveState) -> some View {
        Label { Text(text) } icon: { SaveGlyph(state: state) }
    }

    @ViewBuilder private func row(id: String, status: SidecarWriteQueue.Status, shoot: WindowModel.Shoot) -> some View {
        let name = shoot.photo(id).map { shoot.names.name($0.photo) } ?? shoot.statusLocations[id].map(app.shownName(at:)) ?? id
        if shoot.isWithoutPhotos(shoot.statusLocations[id]) {
            // In a camera folder that couldn't be read, or is empty: nothing
            // to choose about a photo that can't be seen. Opening the card
            // again tries it.
            VStack(alignment: .leading, spacing: 6) {
                glyphLabel("\(name): \(Tile.accessibilityText(score: shoot.score(id))) not saved", app.listState(id))
                Text("Its folder’s photos aren’t shown now. The change is kept until they are.").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("unsaved.\(id)")
        } else {
            row(id: id, name: name, status: status, shoot: shoot)
        }
    }

    @ViewBuilder private func row(id: String, name: String, status: SidecarWriteQueue.Status, shoot: WindowModel.Shoot) -> some View {
        let state = app.listState(id)
        VStack(alignment: .leading, spacing: 6) {
            switch status {
            case .pending:
                if state == .waiting {
                    glyphLabel("\(name): waiting, a card, drive or share isn’t answering", state)
                } else {
                    glyphLabel("\(name): saving…", state)
                }
            case .slow(_, running: false):
                glyphLabel("\(name): not saved yet, the card, drive or share stopped answering; trying again", state)
                Text("Keep it connected.").font(.caption).foregroundStyle(.secondary)
            case .slow:
                // Nothing pending: it's reading the sidecar (after a Discard or a leftover choice).
                glyphLabel(shoot.pending[id]?.isEmpty ?? true ? "\(name): checking its sidecar, the card, drive or share isn’t answering"
                                                              : "\(name): still saving, the card, drive or share isn’t answering",
                           state)
                Text("Keep it connected. Other scores wait until it answers.").font(.caption).foregroundStyle(.secondary)
            case .written:
                EmptyView()
            case .failed(let error, _) where SidecarWriteQueue.canForget(status, pending: shoot.pending[id] ?? SidecarIntent()):
                // Nothing to save, but a step on its sidecar failed: most often
                // the check after a Discard (a save that may have landed).
                glyphLabel("\(name): nothing to save, but its sidecar couldn’t be checked", state)
                Text(error.description).font(.caption).foregroundStyle(.secondary)
                Text("If you discarded a change, the sidecar may still hold it. Retry all checks again. If the card, drive or share won’t be back, forget it: the photo keeps the score shown.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Forget") { app.resolve(id, .forget) }
            case .failed where state == .saving:
                // Its card, drive, share or server stopped answering moments
                // ago: looked for quietly, shown as saving.
                glyphLabel("\(name): saving…", state)
            case .failed(_, let intended) where state == .waiting:
                // Its card, drive, share or server stopped answering: looked
                // for again by itself.
                if let server = app.serverName(of: id) {
                    glyphLabel("\(name): \(Tile.accessibilityText(score: intended.score)) waiting for \(server)", state)
                    Text("It isn’t answering. PhotoX tries again by itself.").font(.caption).foregroundStyle(.secondary)
                } else {
                    glyphLabel("\(name): \(Tile.accessibilityText(score: intended.score)) waiting for its card, drive or share", state)
                    Text("PhotoX tries again by itself. If it’s connected and this stays, open the folder again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Discard my change", role: .destructive) { app.resolve(id, .discardChange) }
            case .failed(let error, let intended):
                glyphLabel("\(name): \(Tile.accessibilityText(score: intended.score)) not saved", state)
                Text(error.description).font(.caption).foregroundStyle(.secondary)
                if error == .notTheSamePhoto {
                    // Retry all leaves it: only a reopen checks the photo again.
                    Text("Open the folder again to save the change (Retry all can’t). If the photo there can’t be matched to it for certain, or another photo now has this name, the change is listed for you to discard.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Discard my change", role: .destructive) { app.resolve(id, .discardChange) }
            case .changedElsewhere(let onDisk, _):
                glyphLabel("\(name) changed on another device or app", state)
                HStack {
                    Button("Keep \(Tile.accessibilityText(score: onDisk.score))") { app.resolve(id, .keepDisk(onDisk: onDisk)) }
                    Button("Use mine: \(Tile.accessibilityText(score: (shoot.pending[id] ?? SidecarIntent()).applied(to: onDisk).score))") {
                        app.resolve(id, .writeMine(onDisk: onDisk))
                    }
                }
                .buttonStyle(.bordered)
            case .leftover(let temp, _) where temp.isOnlyCopy:
                // No sidecar beside it: the interrupted save may be the
                // sidecar's only copy (keywords and all). Restored, never
                // applied; Discard says what it removes.
                glyphLabel("\(name): its sidecar is missing", state)
                Text("PhotoX’s unfinished save of it is the only copy: \(Tile.accessibilityText(score: (temp.intended ?? .empty).score)), with any keywords and other settings it had.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    // Found by label in UI tests: the row's identifier covers its buttons.
                    Button("Restore it") { app.resolve(id, .restoreLeftover) }
                    Button("Discard it…", role: .destructive) { confirmingOnlyCopy = id }
                        .confirmationDialog("Discard the only copy of \(name)’s sidecar?", isPresented: Binding(
                            get: { confirmingOnlyCopy == id }, set: { if !$0 { confirmingOnlyCopy = nil } }
                        ), titleVisibility: .visible) {
                            Button("Discard it", role: .destructive) { app.resolve(id, .discardLeftover) }
                                .accessibilityIdentifier("unsaved.discardOnlyCopy.confirm")
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Any keywords and other settings in it are lost, and this can’t be undone.")
                        }
                }
                .buttonStyle(.bordered)
            case .leftover(let temp, _):
                glyphLabel("\(name): an earlier save was interrupted", state)
                HStack {
                    if let would = temp.intended {
                        // What Apply writes: the interrupted save, with any
                        // newer change on top.
                        Button("Apply: \(Tile.accessibilityText(score: (shoot.pending[id] ?? SidecarIntent()).applied(to: would).score))") {
                            app.resolve(id, .applyLeftover)
                        }
                    }
                    Button("Discard", role: .destructive) { app.resolve(id, .discardLeftover) }
                }
                .buttonStyle(.bordered)
            }
        }
        .accessibilityIdentifier("unsaved.\(id)")
    }

}

/// A change that couldn't be applied or saved, until dismissed.
struct ScoringErrorAlert: ViewModifier {
    @Environment(WindowModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var app = app
        content.alert("Not saved", isPresented: Binding(get: { app.lastError != nil }, set: { if !$0 { app.lastError = nil } })) {
            Button("OK") { app.lastError = nil }
        } message: {
            Text(app.lastError ?? "")
        }
    }
}
