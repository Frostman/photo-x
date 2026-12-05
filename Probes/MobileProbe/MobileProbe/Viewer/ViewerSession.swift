import CoreGraphics
import Foundation
import Metal
import Observation
import UIKit

/// The M2 viewer: browses the picked folder with the shared PhotoX decoders,
/// texture cache and renderer, and measures every image it shows.
///
/// Rules carried over from the Mac app:
/// - HIF/JPG ↔ RAW switch; moving to another photo always goes back to
///   HIF/JPG (`ViewerState.applyCurrentEntry`).
/// - HEIF→RAW auto-swap only when the user's pinch takes pixel zoom above
///   100 % (> 1.02) while HIF/JPG is showing; never back. Off by default.
///   (The Mac swaps at >= 1.0; double-tap to 1:1 stays on HIF/JPG here.)
/// - ±1 neighbours are prefetched as HIF/JPG textures.
///
/// Display pipeline: one decode in flight plus only the LATEST request
/// (older ones are dropped before and after decoding). Each decode is
/// uploaded with `MTLTextureCache.warm` inside its tracked task and then
/// bound from the cache, so no file read or upload outlives `shutdown()`.
/// Prefetch runs only while no display decode is running.
///
/// Read-only: decoders only read files.
@MainActor
@Observable
final class ViewerSession {
    let folderHash: String
    private let folder: URL
    private let cancel: CancelFlag

    private(set) var entries: [PhotoEntry] = []
    private(set) var index = 0
    private(set) var requestedVariant: ImageVariant = .preview
    private(set) var displayedVariant: ImageVariant = .preview
    var autoSwapToRAW = false
    private(set) var message: String?
    private(set) var testRunning: String?
    private(set) var stats: ViewerStats
    /// The grid is showing (the viewer opens on it); the single-photo
    /// canvas stays alive underneath but ignores keys.
    private(set) var showingGrid = true
    /// Grid thumbnails; loads are tracked like every other file read.
    @ObservationIgnored private(set) lazy var thumbnails = GridThumbnails(
        cancel: cancel,
        track: { [weak self] body in self?.track(body) },
        onLoaded: { [weak self] loaded in self?.recordThumbnail(loaded) })

    /// True while a display decode is running or queued.
    var loading: Bool { displayLoop != nil }

    private weak var canvas: CanvasUIView?
    private let previewDecoder = PreviewDecoder(bytesCache: nil)
    /// iOS RAW: Core Image (full sensor resolution). The Mac's ImageIO path
    /// is kept only for the comparison test (it returns the embedded JPEG).
    private let rawDecoder = RAWCoreImageDecoder()
    private let rawImageIODecoder = RAWImageIODecoder()
    /// Photos kept on the GPU (current + RAW + neighbours); adjustable.
    private(set) var cacheCapacity = ViewerSession.textureCapacity
    private let clock = ContinuousClock()

    private struct Request {
        let generation: Int
        let entry: PhotoEntry
        let variant: ImageVariant
        let kind: Kind
        let requestedAt: ContinuousClock.Instant
    }

    private enum Kind { case first, nav, swap, back }

    private var generation = 0
    private var latestRequest: Request?
    private var displayLoop: Task<Void, Never>?
    /// Every task that may read a file or upload; `shutdown()` awaits them all.
    private var work: [UUID: Task<Void, Never>] = [:]
    private var prefetching = false
    /// Bumped when a display decode starts, so prefetch can tell that one
    /// overlapped it (both timings are then contended and aren't recorded per layout).
    private var displayDecodeCount = 0
    private var memoryWarningFlag = false
    private var inBackground = false
    private var observers: [NSObjectProtocol] = []
    /// M3: canvases attached during this session; more than one means
    /// SwiftUI rebuilt the viewer's view (rotation, fold, resize).
    private var canvasAttaches = 0
    private var firstSizeOfCanvas = true
    private var pendingResize: Task<Void, Never>?

    /// Placeholder for cache-hit binds: the renderer binds the cached texture
    /// and never reads this image.
    private static let placeholder: CGImage = {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        return ctx.makeImage()!
    }()

    /// Textures kept: current + RAW + ±1 neighbours.
    static let textureCapacity = 4

    /// Viewers open right now (one per window). Tests that clear or resize
    /// the shared texture cache run only when this is the only one.
    static var openCount = 0
    private static var capacityInUse = 0
    var othersOpen: Bool { Self.openCount > 1 }
    static let othersOpenMessage = "Another window has a viewer open: close it to run tests here."

    /// Largest texture side the GPU accepts: 16384 on Apple family 3+
    /// (every target device), 8192 in the simulator (Apple family 2).
    nonisolated static let maxTextureSide: Int = {
        // Same system default device the shared texture cache uses.
        guard let device = MTLCreateSystemDefaultDevice() else { return 8192 }
        return device.supportsFamily(.apple3) ? 16384 : 8192
    }()

    /// Set when the folder's Write XMP switch is on and the drive matches:
    /// ratings are written to `<stem>.xmp` files. Nil = in memory only.
    let xmpWriter: XMPWriteQueue?
    /// Shown for the whole session when the folder's Write XMP switch is on
    /// but nothing is written (another drive, or the last XMP test needs restoring).
    let xmpNote: String?
    /// With XMP writes on: the ratings already in the sidecars (by
    /// `commonPath`) and the photos whose XMP couldn't be read. Culling waits
    /// for `xmpLoaded`.
    private(set) var xmpRatings: [String: Int] = [:]
    private(set) var xmpUnreadable: Set<String> = []
    private(set) var xmpLoaded = false

    /// The folder's on-screen name and where it lives (icon), for the top bars.
    let title: String
    let symbol: String

    init(folder: URL, folderHash: String, cancel: CancelFlag, xmpWriter: XMPWriteQueue? = nil, xmpNote: String? = nil,
         title: String = "", symbol: String = "folder") {
        self.folder = folder
        self.title = title.isEmpty ? "Folder \(folderHash)" : title
        self.symbol = symbol
        self.xmpWriter = xmpWriter
        self.xmpNote = xmpNote
        self.folderHash = folderHash
        self.cancel = cancel
        stats = ViewerStats(folderHash: folderHash, startedAt: .now, entries: 0, build: DeviceInfo.appVersion)
        // The texture cache is shared by every open viewer (keys are file
        // paths). This folder's old entries are dropped on open and close: a
        // swapped card with the same names must never show the old card's
        // photos. Capacity is the sum of the open viewers' own capacities.
        if Self.openCount == 0 { MTLTextureCache.shared.clear() }
        MTLTextureCache.shared.clear(matching: folder)
        Self.openCount += 1
        Self.capacityInUse += Self.textureCapacity
        MTLTextureCache.shared.setCapacity(Self.capacityInUse)
        stats.cacheCapacity = Self.textureCapacity
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.memoryWarningFlag = true
                self.stats.memoryWarnings += 1
                self.stats.save()
            }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = true
                self.stats.inBackground = true
                self.stats.leftForegroundDuringTest = self.stats.leftForegroundDuringTest || self.testRunning != nil
                self.sampleMemory()
                self.stats.save()
            }
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inBackground = false
                self.stats.inBackground = false
                self.stats.save()
            }
        })
    }

    var entry: PhotoEntry? { entries.indices.contains(index) ? entries[index] : nil }

    /// Keeps the loaded ratings current with what's been rated since, so a
    /// rebuilt viewer screen starts from them, not the ones read at open.
    func noteXMPRating(_ rating: Int?, for path: String) { xmpRatings[path] = rating }

    /// A line for the viewer's message area.
    func show(_ text: String) { message = text }
    var counter: String { entries.isEmpty ? "–" : "\(index + 1) / \(entries.count)" }
    var hasRaw: Bool { entry?.rawURL != nil }

    // MARK: - Lifecycle

    /// Lists the folder by name only (the cheapest method in T3b) and
    /// pairs RAW with HIF/JPG like the Mac app.
    func load() async {
        let folder = self.folder
        let listed = await Task.detached(priority: .userInitiated) { () -> [PhotoEntry] in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var raw: [String: URL] = [:], hif: [String: URL] = [:], jpg: [String: URL] = [:]
            for name in names where !name.hasPrefix(".") {
                let url = folder.appending(path: name, directoryHint: .notDirectory)
                let stem = url.deletingPathExtension().lastPathComponent
                switch url.pathExtension.lowercased() {
                case "arw": raw[stem] = url
                case "hif", "heif", "heic": hif[stem] = url
                case "jpg", "jpeg": jpg[stem] = url
                default: break
                }
            }
            return Set(hif.keys).union(jpg.keys).sorted().compactMap { stem in
                guard let preview = hif[stem] ?? jpg[stem] else { return nil }
                return PhotoEntry(rawURL: raw[stem], previewURL: preview, stem: stem)
            }
        }.value
        guard !cancel.isSet else { return }
        entries = listed
        stats.entries = listed.count
        stats.save()
        if listed.isEmpty { message = "No HIF/JPG files in this folder." }
        startMemorySampler()
        if let drive = xmpWriter?.drive {
            // Part of load, so Done waits for these reads before the drive is released.
            let cancel = self.cancel
            let out = await Task.detached(priority: .userInitiated) {
                XMPWriteQueue.existingRatings(listed, drive: drive, cancel: cancel)
            }.value
            guard !cancel.isSet else { return }
            xmpRatings = out.ratings
            xmpUnreadable = out.unreadable
        }
        xmpLoaded = true
    }

    /// Grid → single photo at `i`. The first open counts as `.first`, later
    /// ones as navigation that isn't a swipe (not in the T8 next-photo numbers).
    func openPhoto(at i: Int) {
        guard !cancel.isSet, testRunning == nil, entries.indices.contains(i) else { return }
        showingGrid = false
        canvas?.reclaimKeyboard()
        // Already showing it, or on its way. A failed or evicted photo is requested again.
        if i == index, generation > 0, let entry,
           loading || MTLTextureCache.shared.get(key(entry, displayedVariant)) != nil { return }
        index = i
        requestedVariant = .preview
        request(.first)
    }

    /// Single photo → grid. Allowed during a test, so Done (on the grid)
    /// can always stop it and release the drive.
    func showGrid() {
        showingGrid = true
    }

    private func recordThumbnail(_ loaded: GridThumbnails.Loaded) {
        guard let image = loaded.image else {
            stats.error("grid thumbnail failed")
            return
        }
        var ms = stats.gridThumbMs ?? []
        ms.append(round2(loaded.ms))
        if ms.count > ViewerStats.maxSamples { ms.removeFirst(ms.count - ViewerStats.maxSamples) }
        stats.gridThumbMs = ms
        if loaded.fullDecode { stats.gridThumbFullDecodes = (stats.gridThumbFullDecodes ?? 0) + 1 }
        if stats.gridThumbPixels == nil { stats.gridThumbPixels = "\(image.width)x\(image.height)" }
    }

    func attach(_ canvas: CanvasUIView) {
        self.canvas = canvas
        canvas.onSwipe = { [weak self] step in self?.step(step) }
        canvas.onToggleVariant = { [weak self] in self?.toggleVariant() }
        canvas.onPixelZoomChanged = { [weak self] previous, current in self?.maybeAutoSwap(previous, current) }
        canvas.isInteractive = { [weak self] in !(self?.showingGrid ?? true) }
        canvas.canStep = { [weak self] delta in
            guard let self else { return false }
            return !self.cancel.isSet && self.testRunning == nil && self.entries.indices.contains(self.index + delta)
        }
        canvas.onKey = { M3Log.shared.key($0) }
        canvas.onResize = { [weak self] size in self?.logResize(size) }
        canvasAttaches += 1
        firstSizeOfCanvas = true
        if canvasAttaches > 1 {
            M3Log.shared.count("viewer-canvas")
            M3Log.shared.add("viewer-canvas", "rebuilt (#\(canvasAttaches) in this session)")
        }
        let traits = canvas.traitCollection
        stats.displayGamut = traits.displayGamut == .P3 ? "P3" : (traits.displayGamut == .SRGB ? "sRGB" : "unspecified")
    }

    /// M3 test 12: what the viewer shows after each size change. The
    /// checklist says whether it looked right; this says what it was.
    /// The first size of each canvas isn't a resize; later ones are logged
    /// once settled for 300 ms (a drag would otherwise log every frame).
    private func logResize(_ size: CGSize) {
        if firstSizeOfCanvas {
            firstSizeOfCanvas = false
            return
        }
        pendingResize?.cancel()
        pendingResize = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let what = showingGrid ? "grid" : "photo \(counter) \(displayedVariant.displayName)"
            let zoom = canvas.map { " · zoom \(Int(($0.pixelZoom * 100).rounded()))%" } ?? ""
            M3Log.shared.count("viewer-layout")
            M3Log.shared.add("viewer-layout", "\(Int(size.width))x\(Int(size.height)) pt · \(what)\(showingGrid ? "" : zoom)")
        }
    }

    /// Stops everything that may touch the drive and waits for all of it.
    /// Called after the activity's cancel flag is set, so nothing new starts.
    func shutdown() async {
        latestRequest = nil
        while let next = work.first {
            await next.value.value
            work[next.key] = nil
        }
        Self.openCount -= 1
        Self.capacityInUse -= cacheCapacity
        MTLTextureCache.shared.clear(matching: folder)
        if Self.openCount == 0 {
            MTLTextureCache.shared.clear()
            Self.capacityInUse = 0
        } else {
            MTLTextureCache.shared.setCapacity(max(Self.capacityInUse, Self.textureCapacity))
        }
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        sampleMemory()
        stats.open = false
        stats.save()
    }

    // MARK: - Navigation and variants

    func step(_ delta: Int) {
        let next = index + delta
        guard !cancel.isSet, !showingGrid, testRunning == nil, entries.indices.contains(next) else { return }
        index = next
        requestedVariant = .preview // same as the Mac: every new photo starts on HIF/JPG
        request(.nav)
    }

    func setVariant(_ variant: ImageVariant) {
        guard !cancel.isSet, !showingGrid, testRunning == nil, variant != requestedVariant else { return }
        guard variant == .preview || hasRaw else { return }
        requestedVariant = variant
        request(variant == .raw ? .swap : .back)
    }

    func toggleVariant() { setVariant(requestedVariant == .preview ? .raw : .preview) }

    /// How many full-size photos stay on the GPU (4 / 8 / 12).
    func setCacheCapacity(_ n: Int) {
        guard !cancel.isSet, testRunning == nil else { return }
        guard !othersOpen else { message = Self.othersOpenMessage; return }
        Self.capacityInUse += n - cacheCapacity
        cacheCapacity = n
        MTLTextureCache.shared.setCapacity(n)
        stats.cacheCapacity = n
        stats.save()
    }

    /// Auto RAW fires only when zoom goes past 100 %. Double-tap lands on
    /// exactly 1:1 and stays on HIF/JPG; the margin absorbs float rounding.
    static let autoSwapAbove: CGFloat = 1.02

    /// One-way: only the crossing above `autoSwapAbove` while HIF/JPG is showing.
    private func maybeAutoSwap(_ previous: CGFloat, _ current: CGFloat) {
        guard autoSwapToRAW, previous > 0, previous <= Self.autoSwapAbove, current > Self.autoSwapAbove,
              requestedVariant == .preview, hasRaw, testRunning == nil, !cancel.isSet else { return }
        stats.autoSwaps += 1
        setVariant(.raw)
    }

    private func key(_ entry: PhotoEntry, _ variant: ImageVariant) -> DecodeKey {
        DecodeKey(entryID: entry.commonPath, variant: variant, decoder: .imageIO)
    }

    // MARK: - Display pipeline

    private func request(_ kind: Kind) {
        guard let entry, !cancel.isSet else { return }
        generation += 1
        let req = Request(generation: generation, entry: entry, variant: requestedVariant, kind: kind,
                          requestedAt: clock.now)
        // Already uploaded (prefetched, or seen before): bind right away.
        if MTLTextureCache.shared.get(key(entry, req.variant)) != nil {
            latestRequest = nil
            bind(req, hit: true, decodedAt: req.requestedAt, uploadedAt: req.requestedAt)
            return
        }
        // Otherwise queue it; only the latest queued request survives.
        latestRequest = req
        guard displayLoop == nil else { return }
        let id = UUID()
        let loop = Task { [weak self] in
            guard let self else { return }
            while let next = self.latestRequest, !self.cancel.isSet {
                self.latestRequest = nil
                await self.process(next)
            }
            self.displayLoop = nil
            self.work[id] = nil
            if !self.cancel.isSet { self.prefetchNeighbours() }
        }
        displayLoop = loop
        work[id] = loop
    }

    private func isCurrent(_ req: Request) -> Bool { req.generation == generation && !cancel.isSet }

    private func process(_ req: Request) async {
        guard isCurrent(req) else { return }
        let k = key(req.entry, req.variant)
        if MTLTextureCache.shared.get(k) != nil {
            // It waited in the queue, so it isn't an instant prefetched nav.
            bind(req, hit: false, decodedAt: clock.now, uploadedAt: clock.now)
            return
        }
        guard let url = req.variant == .raw ? req.entry.rawURL : req.entry.previewURL else { return }
        // Decode time starts here, not when the request was queued.
        let decodeStart = clock.now
        displayDecodeCount += 1
        // A prefetch already running may be decoding this same file.
        // A prefetch or grid thumbnail loads running now may read the same drive.
        let overlapsPrefetch = prefetching || thumbnails.isBusy
        do {
            let decoded = req.variant == .raw
                ? try await rawDecoder.decode(url: url)
                : try await previewDecoder.decode(url: url)
            let decodedAt = clock.now
            let decodeMs = BenchmarkRunnerTime.ms(decodedAt - decodeStart)
            recordDecode(req.variant, decoded, decodeMs)
            // A newer request arrived while decoding: drop this one.
            guard isCurrent(req) else { return }
            let (image, scaled) = await Task.detached { Self.fitForGPU(decoded.cgImage) }.value
            if scaled { stats.downscaledForGPULimit = true }
            guard !cancel.isSet else { return }
            _ = try await MTLTextureCache.shared.warm(cgImage: image, key: k, orientation: decoded.orientation)
            let uploadedAt = clock.now
            if !overlapsPrefetch, !prefetching, !thumbnails.isBusy {
                recordFormat(url, decoded, decodeMs: decodeMs, uploadMs: BenchmarkRunnerTime.ms(uploadedAt - decodedAt))
            }
            if req.variant == .raw {
                stats.rawUploadMs.append(round2(BenchmarkRunnerTime.ms(uploadedAt - decodedAt)))
            } else {
                stats.hifUploadMs.append(round2(BenchmarkRunnerTime.ms(uploadedAt - decodedAt)))
            }
            guard isCurrent(req) else { return }
            bind(req, hit: false, decodedAt: decodedAt, uploadedAt: uploadedAt)
        } catch {
            stats.error("decode/upload \(req.variant.displayName): \(FolderStore.describe(error))")
            if isCurrent(req) { message = "Couldn't show this \(req.variant.displayName) file." }
        }
    }

    /// Binds a texture that is already in the cache (synchronous renderer
    /// path) and records the request's timing.
    private func bind(_ req: Request, hit: Bool, decodedAt: ContinuousClock.Instant,
                      uploadedAt: ContinuousClock.Instant) {
        guard let canvas, !cancel.isSet else { return }
        let k = key(req.entry, req.variant)
        // Check first: binding a missing key would upload the 1×1 placeholder.
        guard MTLTextureCache.shared.get(k) != nil else {
            stats.error("texture evicted before bind")
            return
        }
        if req.kind == .nav || req.kind == .first { canvas.resetToFit() }
        canvas.setImage(Self.placeholder, token: "\(req.generation)", orientation: 1, key: k)
        displayedVariant = req.variant
        message = nil
        let total = round2(BenchmarkRunnerTime.ms(clock.now - req.requestedAt))
        switch req.kind {
        case .nav: if hit { stats.navHitMs.append(total) } else { stats.navMissMs.append(total) }
        case .swap: stats.rawSwapMs.append(total)
        case .first, .back: break
        }
        if stats.edrHeadroomPotential == nil, let screen = canvas.window?.windowScene?.screen {
            stats.edrHeadroomPotential = (Double(screen.potentialEDRHeadroom) * 10).rounded() / 10
        }
        sampleMemory()
        stats.save()
        if displayLoop == nil, req.variant == .preview { prefetchNeighbours() }
    }

    private func recordDecode(_ variant: ImageVariant, _ decoded: DecodedImage, _ ms: Double) {
        let pixels = "\(decoded.cgImage.width)x\(decoded.cgImage.height)"
        if variant == .raw {
            stats.rawDecodeMs.append(round2(ms))
            stats.rawPixels = pixels
            stats.rawColorSpace = decoded.colorSpaceName
        } else {
            stats.hifDecodeMs.append(round2(ms))
            stats.hifPixels = pixels
            stats.hifColorSpace = decoded.colorSpaceName
        }
    }

    private func recordFormat(_ url: URL, _ decoded: DecodedImage, decodeMs: Double, uploadMs: Double) {
        let key = "\(url.pathExtension.uppercased()) · \(Self.describeLayout(decoded.cgImage))"
        var formats = stats.formats ?? [:]
        // A handful of keys in practice; cap in case a folder is unusually mixed.
        guard formats[key] != nil || formats.count < 8 else { return }
        var t = formats[key] ?? ViewerStats.FormatTimes()
        t.decodeMs.append(round2(decodeMs))
        t.uploadMs.append(round2(uploadMs))
        let excess = t.decodeMs.count - ViewerStats.maxSamples
        if excess > 0 {
            t.decodeMs.removeFirst(excess)
            t.uploadMs.removeFirst(excess)
        }
        formats[key] = t
        stats.formats = formats
    }

    /// The decoded CGImage's pixel layout, e.g. "10-bit/32bpp noneSkipFirst 32little SRGB".
    nonisolated static func describeLayout(_ cg: CGImage) -> String {
        let info = cg.bitmapInfo
        let float = info.contains(.floatComponents) ? " float" : ""
        let alpha: String
        switch cg.alphaInfo {
        case .none: alpha = "none"
        case .premultipliedLast: alpha = "premultipliedLast"
        case .premultipliedFirst: alpha = "premultipliedFirst"
        case .last: alpha = "last"
        case .first: alpha = "first"
        case .noneSkipLast: alpha = "noneSkipLast"
        case .noneSkipFirst: alpha = "noneSkipFirst"
        case .alphaOnly: alpha = "alphaOnly"
        @unknown default: alpha = "alpha?\(cg.alphaInfo.rawValue)"
        }
        let order: String
        switch cg.byteOrderInfo {
        case .orderDefault: order = "default"
        case .order16Little: order = "16little"
        case .order32Little: order = "32little"
        case .order16Big: order = "16big"
        case .order32Big: order = "32big"
        default: order = "order?\(cg.byteOrderInfo.rawValue)"
        }
        let space = (cg.colorSpace?.name as String?).map { $0.replacingOccurrences(of: "kCGColorSpace", with: "") } ?? "?"
        return "\(cg.bitsPerComponent)-bit\(float)/\(cg.bitsPerPixel)bpp \(alpha) \(order) \(space)"
    }

    /// ±1 neighbours as HIF/JPG textures, one at a time, only while no
    /// display decode is running (and never during a test). Tracked, so
    /// `shutdown()` waits for it.
    private func prefetchNeighbours() {
        guard !prefetching, displayLoop == nil, testRunning == nil, !cancel.isSet else { return }
        let around = index
        let candidates = [around + 1, around - 1].filter { entries.indices.contains($0) }.map { entries[$0] }
        guard !candidates.isEmpty else { return }
        prefetching = true
        track { [weak self] in
            guard let self else { return }
            defer {
                self.prefetching = false
                // Stepped aside because the user moved on: prefetch around
                // the new photo once nothing else is running.
                if self.index != around, self.displayLoop == nil, self.testRunning == nil, !self.cancel.isSet {
                    self.prefetchNeighbours()
                }
            }
            for neighbour in candidates {
                // Yield to the user: stop if they navigated or a decode started.
                guard !self.cancel.isSet, self.index == around, self.displayLoop == nil,
                      self.testRunning == nil else { return }
                let k = self.key(neighbour, .preview)
                if MTLTextureCache.shared.get(k) != nil { continue }
                let t0 = self.clock.now
                let displayDecodesBefore = self.displayDecodeCount
                do {
                    let decoded = try await self.previewDecoder.decode(url: neighbour.previewURL)
                    let t1 = self.clock.now
                    guard !self.cancel.isSet else { return }
                    let (image, scaled) = await Task.detached { Self.fitForGPU(decoded.cgImage) }.value
                    if scaled { self.stats.downscaledForGPULimit = true }
                    // A test may have started meanwhile (memory test clears the cache).
                    guard !self.cancel.isSet, self.testRunning == nil else { return }
                    _ = try await MTLTextureCache.shared.warm(cgImage: image, key: k, orientation: decoded.orientation)
                    let t2 = self.clock.now
                    self.stats.prefetchMs.append(self.round2(BenchmarkRunnerTime.ms(t2 - t0)))
                    if self.displayDecodeCount == displayDecodesBefore {
                        self.recordFormat(neighbour.previewURL, decoded, decodeMs: BenchmarkRunnerTime.ms(t1 - t0),
                                          uploadMs: BenchmarkRunnerTime.ms(t2 - t1))
                    }
                } catch {
                    self.stats.error("prefetch: \(FolderStore.describe(error))")
                }
            }
        }
    }

    // MARK: - Memory sampling

    /// Samples footprint every 150 ms while the viewer is open, so the
    /// transient peak during decode + upload is caught.
    private func startMemorySampler() {
        track { [weak self] in
            while let self, !self.cancel.isSet {
                self.sampleMemory()
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private var lastSavedPeakMB = 0
    /// Highest footprint since `resetTestPeak()`, for per-test peaks.
    private var testPeakMB = 0
    private func resetTestPeak() { testPeakMB = MemoryInfo.footprintMB }

    private func sampleMemory() {
        let fp = MemoryInfo.footprintMB
        testPeakMB = max(testPeakMB, fp)
        stats.footprintPeakMB = max(stats.footprintPeakMB ?? fp, fp)
        // Persist a rising peak right away: a kill mid-decode must not lose it.
        if let peak = stats.footprintPeakMB, peak >= lastSavedPeakMB + 50 {
            lastSavedPeakMB = peak
            stats.save()
        }
        stats.footprintLastMB = fp
        let avail = MemoryInfo.availableMB
        if avail > 0 {
            stats.availableMinMB = min(stats.availableMinMB ?? avail, avail)
            stats.availableLastMB = avail
        }
    }

    fileprivate func track(_ body: @escaping @MainActor () async -> Void) {
        guard !cancel.isSet else { return }
        let id = UUID()
        work[id] = Task { [weak self] in
            await body()
            self?.work[id] = nil
        }
    }

    private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    /// Simulator only: A1 II frames (8640 px) exceed the simulator GPU's
    /// 8192 px limit, which aborts in Metal's texture validation. Scale
    /// down just enough so the viewer still runs there; real devices
    /// always get the full image. Flagged in the report.
    nonisolated static func fitForGPU(_ image: CGImage) -> (CGImage, Bool) {
        let side = max(image.width, image.height)
        guard side > maxTextureSide else { return (image, false) }
        let scale = Double(maxTextureSide) / Double(side)
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return (image, false) }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (ctx.makeImage() ?? image, true)
    }

    // MARK: - T9b memory limit test

    /// The simulator reports 0 MB available, so the floor check never trips
    /// there; cap it so a simulator run can't eat the host Mac's memory.
    #if targetEnvironment(simulator)
    static let memoryTestMaxFrames = 4
    #else
    static let memoryTestMaxFrames = 40
    #endif

    /// How many full-size photos the app can really keep on the GPU: renders
    /// the current HIF/JPG once into the 8-bit buffer the canvas uses, then
    /// creates mipmapped textures from it (exactly what the photo cache
    /// holds) until iOS sends a memory warning, available memory would no
    /// longer fit two more textures plus 150 MB, or the cap is reached.
    /// Decoded CGImages aren't used: M2 showed iOS doesn't count them as
    /// app memory until drawn. Progress is saved after every texture.
    /// Tests wait until the current photo and its neighbours have loaded, so
    /// a decode or prefetch can't overlap and skew the numbers.
    private func readyForTest() -> Bool {
        guard displayLoop == nil, !prefetching else {
            message = "Wait until the photo has finished loading, then start the test."
            return false
        }
        return true
    }

    func runMemoryTest() {
        guard !othersOpen else { message = Self.othersOpenMessage; return }
        guard testRunning == nil, let entry, !cancel.isSet, readyForTest() else { return }
        testRunning = "Memory test…"
        memoryWarningFlag = false
        MTLTextureCache.shared.clear()
        let url = entry.previewURL
        let startAvail = MemoryInfo.availableMB
        track { [weak self] in
            guard let self else { return }
            var result = ViewerStats.MemoryTest(entitlementRequested: ProbeBuild.increasedMemoryLimitEntitlementRequested,
                                                availableAtStartMB: startAvail, framesHeld: 0, frameMB: 0,
                                                footprintAtStopMB: MemoryInfo.footprintMB,
                                                availableAtStopMB: startAvail, stoppedBy: "running")
            result.unit = "texture"
            // Decode once, fit to the GPU limit (simulator), keep only the
            // 8-bit buffer; the decoded image is released before the loop.
            let pixels: (Int, Int, Data)? = await {
                guard let decoded = try? await self.previewDecoder.decode(url: url) else { return nil }
                return await Task.detached {
                    Self.bitmap8bit(Self.fitForGPU(decoded.cgImage).0)
                }.value
            }()
            guard let pixels, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                result.stoppedBy = "setup-failed"
                self.stats.error("memory test setup failed")
                self.stats.memoryTest = result
                self.stats.save()
                self.testRunning = nil
                self.request(.back)
                return
            }
            let (w, h, data) = pixels
            var held: [MTLTexture] = []
            while true {
                if self.cancel.isSet { result.stoppedBy = "stopped"; break }
                if self.memoryWarningFlag { result.stoppedBy = "memory-warning"; break }
                let avail = MemoryInfo.availableMB
                let needed = result.frameMB > 0 ? 2 * result.frameMB + 150 : 700
                if avail > 0, avail < needed { result.stoppedBy = "available-floor"; break }
                if held.count >= Self.memoryTestMaxFrames { result.stoppedBy = "limit-reached"; break }
                let made = await Task.detached { () async -> MTLTexture? in
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h,
                                                                     mipmapped: true)
                    d.usage = [.shaderRead]
                    d.storageMode = .shared
                    guard let t = device.makeTexture(descriptor: d) else { return nil }
                    data.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                                                     withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
                    guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
                    blit.generateMipmaps(for: t)
                    blit.endEncoding()
                    return await GPUWait.commitAndWait(cmd) ? t : nil
                }.value
                guard let texture = made else { result.stoppedBy = "texture-failed"; break }
                held.append(texture)
                // allocatedSize is 0 in the simulator; fall back to the computed
                // size (8-bit BGRA + one third for mipmaps).
                let computedMB = w * h * 4 * 4 / 3 / 1_048_576
                result.frameMB = max(texture.allocatedSize / 1_048_576, computedMB)
                result.framesHeld = held.count
                result.footprintAtStopMB = MemoryInfo.footprintMB
                result.footprintPeakMB = max(result.footprintPeakMB, result.footprintAtStopMB)
                result.availableAtStopMB = MemoryInfo.availableMB
                self.testRunning = "Memory test: \(held.count) photos on the GPU, \(result.footprintAtStopMB) MB used"
                self.stats.memoryTest = result
                self.stats.save()
            }
            result.footprintAtStopMB = MemoryInfo.footprintMB
            result.footprintPeakMB = max(result.footprintPeakMB, result.footprintAtStopMB)
            result.availableAtStopMB = MemoryInfo.availableMB
            held.removeAll()
            self.stats.memoryTest = result
            self.stats.save()
            self.testRunning = nil
            self.message = "Memory test: \(result.framesHeld) full-size photos fit on the GPU (\(result.stoppedBy))."
            self.request(.back)
        }
    }

    /// The shared canvas uploader (`TextureUpload.makeTexture`, as
    /// `MTLTextureCache` calls it, mipmaps included). Used to time "decode
    /// then upload" without touching the shared cache. The texture is
    /// discarded.
    private nonisolated static func uploadLikeCanvas(_ image: CGImage) -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return false }
        return (try? TextureUpload.makeTexture(image, device: device, queue: queue)) != nil
    }

    /// The redraw's 8-bit BGRA sRGB pixels (`TextureUpload.redrawBGRA8`).
    private nonisolated static func bitmap8bit(_ image: CGImage) -> (Int, Int, Data)? {
        guard let ctx = TextureUpload.redrawBGRA8(image), let base = ctx.data else { return nil }
        return (image.width, image.height, Data(bytes: base, count: ctx.bytesPerRow * image.height))
    }

    // MARK: - Upload comparison

    /// Times the current HIF/JPG through every decode and upload path in
    /// `UploadComparison` and checks they give the same pixels.
    func runUploadComparison() {
        guard !othersOpen else { message = Self.othersOpenMessage; return }
        guard testRunning == nil, let url = entry?.previewURL, !cancel.isSet, readyForTest() else { return }
        testRunning = "Comparing uploads (about 30 s)…"
        let cancel = self.cancel
        let maxSide = Self.maxTextureSide
        track { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                UploadComparison.run(url: url, maxSide: maxSide, cancelled: { cancel.isSet })
            }.value
            guard let self else { return }
            self.sampleMemory()
            self.stats.uploadComparison = result
            self.stats.save()
            self.testRunning = nil
            let current = result.rows.first?.totalMs
            let best = result.rows.filter { $0.totalMs != nil }.min { $0.totalMs! < $1.totalMs! }
            self.message = "Upload comparison (\(result.format ?? "?")): current \(current.map { "\(Int($0)) ms" } ?? "–")"
                + (best.map { " · fastest: \($0.name) \(Int($0.totalMs!)) ms" } ?? "")
        }
    }

    // MARK: - RAW decoder comparison

    /// Decodes the current photo's ARW with both decoders and records size,
    /// colour space, time and memory, plus whether Core Image lists the A1 II.
    func runRawComparison() {
        guard !othersOpen else { message = Self.othersOpenMessage; return }
        guard testRunning == nil, let raw = entry?.rawURL, !cancel.isSet, readyForTest() else { return }
        testRunning = "Comparing RAW decoders…"
        track { [weak self] in
            guard let self else { return }
            var cmp = ViewerStats.RawComparison()
            let support = RAWCoreImageDecoder.a1IISupport
            cmp.coreImageListsA1II = support.listed
            cmp.coreImageSonyModels = support.sonyModels
            // Each path runs twice: the first pays cold costs (file read,
            // Core Image warm-up), the second is the warm figure reported as
            // `ms`; the first is kept as `coldMs`. Same order for all paths.
            // 1–2: decode to an image, then the canvas uploader's work.
            for (name, decoder) in [("imageIO", self.rawImageIODecoder as any ImageDecoder),
                                    ("coreImage", self.rawDecoder as any ImageDecoder)] {
                var row = ViewerStats.RawComparison.Decode()
                for pass in 0 ..< 2 {
                    guard !self.cancel.isSet else { break }
                    let before = MemoryInfo.footprintMB
                    self.resetTestPeak()
                    let t = self.clock.now
                    do {
                        let d = try await decoder.decode(url: raw)
                        let ms = self.round2(BenchmarkRunnerTime.ms(self.clock.now - t))
                        let u = self.clock.now
                        let fitted = await Task.detached { Self.fitForGPU(d.cgImage).0 }.value
                        let uploaded = await Task.detached(operation: { Self.uploadLikeCanvas(fitted) }).value
                        let uploadMs = self.round2(BenchmarkRunnerTime.ms(self.clock.now - u))
                        self.sampleMemory()
                        if pass == 0 {
                            row.coldMs = ms
                        } else {
                            row.ms = ms
                            row.uploadMs = uploaded ? uploadMs : nil
                            row.pixels = "\(d.cgImage.width)x\(d.cgImage.height)"
                            row.colorSpace = d.colorSpaceName
                            row.bitsPerComponent = d.cgImage.bitsPerComponent
                            row.peakDeltaMB = self.testPeakMB - before
                            if !uploaded { row.error = "upload failed" }
                        }
                    } catch {
                        row.error = FolderStore.describe(error)
                        break
                    }
                }
                if name == "imageIO" { cmp.imageIO = row } else { cmp.coreImage = row }
            }
            // 3: Core Image straight into a GPU texture (shared, warmed context).
            var direct = ViewerStats.RawComparison.Decode()
            for pass in 0 ..< 2 {
                guard !self.cancel.isSet else { break }
                let before = MemoryInfo.footprintMB
                do {
                    let r = try await RAWCoreImageDecoder.renderToTexture(url: raw, maxSide: Self.maxTextureSide)
                    if pass == 0 {
                        direct.coldMs = self.round2(r.ms)
                    } else {
                        direct.ms = self.round2(r.ms)
                        direct.colorSpace = "CIRAWFilter→texture sRGB"
                        direct.peakDeltaMB = r.footprintMB - before
                    }
                } catch {
                    direct.error = (error as? RAWCoreImageDecoder.DirectRenderError) == .exceedsGPULimit
                        ? "exceeds GPU texture limit (simulator)" : FolderStore.describe(error)
                    break
                }
            }
            if !self.cancel.isSet { cmp.coreImageToTexture = direct }
            self.stats.rawComparison = cmp
            self.stats.save()
            self.testRunning = nil
            let directText = cmp.coreImageToTexture?.ms.map { "\(Int($0)) ms" } ?? "failed"
            self.message = "RAW: ImageIO \(cmp.imageIO?.pixels ?? "failed") · Core Image \(cmp.coreImage?.pixels ?? "failed") · direct to GPU \(directText)"
        }
    }

    // MARK: - T10 thermal test

    /// 5 minutes of back-to-back full HIF/JPG decodes (cycling through the
    /// folder, not displayed), recording decode time and thermal state per
    /// 30 s window. Stops after 10 decode failures in a row.
    func runThermalTest() {
        guard !othersOpen else { message = Self.othersOpenMessage; return }
        guard testRunning == nil, !entries.isEmpty, !cancel.isSet else { return }
        testRunning = "Thermal test…"
        let urls = entries.map(\.previewURL)
        track { [weak self] in
            guard let self else { return }
            let start = self.clock.now
            var windowStart = start
            var window: [Double] = []
            var result = ViewerStats.ThermalTest(seconds: 0, decodes: 0, decodeMsPerWindow: [], thermalPerWindow: [],
                                                 stoppedBy: "running")
            var i = 0, failuresInARow = 0
            func closeWindow() {
                guard !window.isEmpty else { return }
                result.decodeMsPerWindow.append(Stats(window).p50)
                result.thermalPerWindow.append(ProbeReport.thermalName(ProcessInfo.processInfo.thermalState))
                window.removeAll()
            }
            while true {
                if self.cancel.isSet { result.stoppedBy = "stopped"; break }
                if BenchmarkRunnerTime.ms(self.clock.now - start) >= 300_000 { result.stoppedBy = "done"; break }
                if failuresInARow >= 10 { result.stoppedBy = "decode-failed"; break }
                let t = self.clock.now
                do {
                    _ = try await self.previewDecoder.decode(url: urls[i % urls.count])
                    failuresInARow = 0
                    window.append(BenchmarkRunnerTime.ms(self.clock.now - t))
                    result.decodes += 1
                } catch {
                    failuresInARow += 1
                    self.stats.error("thermal decode: \(FolderStore.describe(error))")
                }
                i += 1
                if BenchmarkRunnerTime.ms(self.clock.now - windowStart) >= 30_000 {
                    closeWindow()
                    windowStart = self.clock.now
                    result.seconds = (BenchmarkRunnerTime.ms(self.clock.now - start) / 100).rounded() / 10
                    self.stats.thermalTest = result
                    self.stats.save()
                    self.testRunning = "Thermal test: \(Int(result.seconds)) s of 300 · \(result.thermalPerWindow.last ?? "?")"
                }
            }
            closeWindow()
            result.seconds = (BenchmarkRunnerTime.ms(self.clock.now - start) / 100).rounded() / 10
            self.stats.thermalTest = result
            self.stats.save()
            self.testRunning = nil
            self.message = "Thermal test \(result.stoppedBy) after \(Int(result.seconds)) s."
        }
    }
}

/// Build facts the report needs.
enum ProbeBuild {
    /// The project requests com.apple.developer.kernel.increased-memory-limit
    /// (M2+). Whether the signed app actually carries it is checked on the
    /// archive before upload; the "available at start" figures show the effect.
    static let increasedMemoryLimitEntitlementRequested = true
}

/// `ms(_:)` lives at file scope in BenchmarkRunner.swift; this alias keeps
/// call sites inside @MainActor types unambiguous.
enum BenchmarkRunnerTime {
    static func ms(_ d: Duration) -> Double { PhotoXProbe.ms(d) }
}
