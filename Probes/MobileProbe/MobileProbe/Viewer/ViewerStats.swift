import Foundation

/// What the M2 viewer measured in one session (tests 8, 9, 10, 11). Counts,
/// timings and memory only: no file or folder names. Saved after every
/// image so a session that iOS kills (e.g. for memory) is still reported
/// on the next launch.
struct ViewerStats: Codable, Sendable {
    var folderHash: String
    var startedAt: Date
    var entries: Int
    /// Build that recorded the session (reports can carry an old session).
    var build: String
    /// Still true on disk if the app died while the viewer was open.
    var open = true
    /// Set once, on the first launch after the app died with the viewer
    /// open; kept so later reports still say so.
    var endedUnexpectedly: Bool?
    /// Whether the app was in the background when it was last saved: an
    /// end while in the background is usually iOS evicting a suspended app,
    /// an end in the foreground more likely a memory kill.
    var inBackground = false
    var leftForegroundDuringTest = false

    // T8: per variant, decode = read + decode to CGImage, upload = CGImage
    // → GPU texture bound, total = request → on screen.
    var hifDecodeMs: [Double] = []
    var hifUploadMs: [Double] = []
    var rawDecodeMs: [Double] = []
    var rawUploadMs: [Double] = []
    /// Swipe → next photo's HIF/JPG on screen; `navHitMs` when the ±1
    /// prefetch had already uploaded it.
    var navMissMs: [Double] = []
    var navHitMs: [Double] = []
    /// RAW switch (or auto-swap) → RAW on screen.
    var rawSwapMs: [Double] = []
    var autoSwaps = 0
    var prefetchMs: [Double] = []
    /// Grid thumbnails (Mac filmstrip loader): read + decode per thumbnail.
    /// Optional so sessions saved by older builds still decode.
    var gridThumbMs: [Double]?
    var gridThumbPixels: String?
    /// Thumbnails that needed a full-image decode (no embedded thumbnail).
    var gridThumbFullDecodes: Int?
    var hifPixels: String?
    var rawPixels: String?
    var hifColorSpace: String?
    var rawColorSpace: String?
    /// Per file type and decoded pixel layout ("HIF · 10-bit/32bpp noneSkipFirst
    /// 32little SRGB"): decode and upload times from the display path and
    /// prefetch, skipping samples where the two overlapped. Shows which
    /// layouts make the canvas uploader's CPU redraw expensive. Each list
    /// keeps the last `maxSamples`.
    var formats: [String: FormatTimes]?
    /// Tests ▸ Upload comparison (HIF or JPG).
    var uploadComparison: UploadComparison.Result?
    struct FormatTimes: Codable {
        var decodeMs: [Double] = []
        var uploadMs: [Double] = []
    }
    /// True if images had to be scaled down to fit the GPU's texture limit
    /// (simulator only; upload timings then aren't device-representative).
    var downscaledForGPULimit = false

    // T9 while browsing, sampled every 150 ms while the viewer is open.
    var footprintPeakMB: Int?
    var footprintLastMB: Int?
    var availableMinMB: Int?
    var availableLastMB: Int?
    var memoryWarnings = 0

    /// Photos kept on the GPU during the session (last setting). Optional so
    /// sessions saved by older builds still decode.
    var cacheCapacity: Int?

    // T9b memory limit test, T10 thermal test (separate buttons).
    var memoryTest: MemoryTest?
    var rawComparison: RawComparison?
    var thermalTest: ThermalTest?

    // T11 display facts.
    var displayGamut: String?
    var edrHeadroomPotential: Double?

    var errors: [String] = []
    var errorCount = 0

    struct MemoryTest: Codable, Sendable {
        var entitlementRequested: Bool
        /// "texture" (M2.1+: full-size mipmapped GPU textures); nil = older
        /// builds, which held CGImages. Optional so old sessions still decode.
        var unit: String?
        var availableAtStartMB: Int
        var framesHeld: Int
        var frameMB: Int
        var footprintAtStopMB: Int
        /// Highest footprint seen while frames were being added.
        var footprintPeakMB: Int = 0
        var availableAtStopMB: Int
        /// "memory-warning", "available-floor", "limit-reached", "stopped", "running" (if killed)
        var stoppedBy: String
    }

    struct RawComparison: Codable, Sendable {
        struct Decode: Codable, Sendable {
            var pixels: String?
            var colorSpace: String?
            var bitsPerComponent: Int?
            var ms: Double?
            /// Peak footprint during the decode minus footprint before it.
            var peakDeltaMB: Int?
            /// For "decode then upload" paths: the canvas uploader's CPU copy
            /// + texture + mipmaps (same algorithm as MTLTextureCache).
            var uploadMs: Double?
            /// First of two runs (cold file read / Core Image warm-up);
            /// `ms` is the second, warm run.
            var coldMs: Double?
            var error: String?
        }
        var imageIO: Decode?
        var coreImage: Decode?
        /// Core Image rendered straight into a GPU texture (no CGImage).
        var coreImageToTexture: Decode?
        var coreImageListsA1II = false
        var coreImageSonyModels = 0
    }

    struct ThermalTest: Codable, Sendable {
        var seconds: Double
        var decodes: Int
        /// Median HIF decode per 30 s window.
        var decodeMsPerWindow: [Double]
        /// Thermal state per 30 s window.
        var thermalPerWindow: [String]
        var stoppedBy: String
    }

    /// Keep the on-disk file small: per-image arrays are capped.
    static let maxSamples = 400

    mutating func error(_ m: String) {
        errorCount += 1
        if errors.count < 20 { errors.append(m) }
    }

    // MARK: Persistence (survives a jetsam kill)

    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoXProbe/viewer-session.json")
    }

    func save() {
        var copy = self
        for kp in [\ViewerStats.hifDecodeMs, \.hifUploadMs, \.rawDecodeMs, \.rawUploadMs,
                   \.navMissMs, \.navHitMs, \.rawSwapMs, \.prefetchMs] {
            if copy[keyPath: kp].count > Self.maxSamples { copy[keyPath: kp].removeFirst(copy[keyPath: kp].count - Self.maxSamples) }
        }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(copy).write(to: Self.url, options: .atomic)
    }

    static func loadLast() -> ViewerStats? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? dec.decode(ViewerStats.self, from: $0) }
    }
}

/// Compact form for the shareable report: percentiles instead of samples.
struct ViewerSummary: Codable, Sendable {
    var folderHash: String
    var startedAt: Date
    var build: String
    var entries: Int
    /// True if the session never closed: the app was killed while the
    /// viewer was open. `endedInBackground` tells eviction from a likely
    /// foreground memory kill.
    var endedUnexpectedly: Bool
    var endedInBackground: Bool
    var leftForegroundDuringTest: Bool
    var hifDecodeMs: Stats
    var hifUploadMs: Stats
    var rawDecodeMs: Stats
    var rawUploadMs: Stats
    var navMissMs: Stats
    var navHitMs: Stats
    var rawSwapMs: Stats
    var prefetchMs: Stats
    var autoSwaps: Int
    var hifPixels: String?
    var rawPixels: String?
    var hifColorSpace: String?
    var rawColorSpace: String?
    var gridThumbMs: Stats?
    var gridThumbPixels: String?
    var gridThumbFullDecodes: Int?
    var formats: [String: FormatSummary]?
    var uploadComparison: UploadComparison.Result?
    struct FormatSummary: Codable {
        var decodeMs: Stats
        var uploadMs: Stats
    }
    var downscaledForGPULimit: Bool
    var footprintPeakMB: Int?
    var footprintLastMB: Int?
    var availableMinMB: Int?
    var memoryWarnings: Int
    var memoryTest: ViewerStats.MemoryTest?
    var rawComparison: ViewerStats.RawComparison?
    var cacheCapacity: Int?
    var thermalTest: ViewerStats.ThermalTest?
    var displayGamut: String?
    var edrHeadroomPotential: Double?
    var errors: [String]
    var errorCount: Int

    init(_ s: ViewerStats) {
        folderHash = s.folderHash
        startedAt = s.startedAt
        build = s.build
        entries = s.entries
        endedUnexpectedly = s.endedUnexpectedly ?? false
        endedInBackground = s.inBackground
        leftForegroundDuringTest = s.leftForegroundDuringTest
        hifDecodeMs = Stats(s.hifDecodeMs)
        hifUploadMs = Stats(s.hifUploadMs)
        rawDecodeMs = Stats(s.rawDecodeMs)
        rawUploadMs = Stats(s.rawUploadMs)
        navMissMs = Stats(s.navMissMs)
        navHitMs = Stats(s.navHitMs)
        rawSwapMs = Stats(s.rawSwapMs)
        prefetchMs = Stats(s.prefetchMs)
        autoSwaps = s.autoSwaps
        hifPixels = s.hifPixels
        rawPixels = s.rawPixels
        hifColorSpace = s.hifColorSpace
        rawColorSpace = s.rawColorSpace
        gridThumbMs = s.gridThumbMs.map { Stats($0) }
        gridThumbPixels = s.gridThumbPixels
        gridThumbFullDecodes = s.gridThumbFullDecodes
        uploadComparison = s.uploadComparison
        formats = s.formats?.mapValues { FormatSummary(decodeMs: Stats($0.decodeMs), uploadMs: Stats($0.uploadMs)) }
        downscaledForGPULimit = s.downscaledForGPULimit
        footprintPeakMB = s.footprintPeakMB
        footprintLastMB = s.footprintLastMB
        availableMinMB = s.availableMinMB
        memoryWarnings = s.memoryWarnings
        memoryTest = s.memoryTest
        rawComparison = s.rawComparison
        cacheCapacity = s.cacheCapacity
        thermalTest = s.thermalTest
        displayGamut = s.displayGamut
        edrHeadroomPotential = s.edrHeadroomPotential
        errors = s.errors
        errorCount = s.errorCount
    }
}
