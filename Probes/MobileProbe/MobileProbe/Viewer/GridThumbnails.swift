import CoreGraphics
import Foundation

/// Grid thumbnails through the Mac filmstrip's `ThumbnailLoader` (the
/// camera's embedded ~160×120 JPEG, cropped to 3:2 and rotated), so the grid
/// shows exactly what the Mac filmstrip shows.
///
/// - At most `maxConcurrent` loads run at once. The newest request goes
///   first, so the cells the user just scrolled to fill in first.
/// - A cell that scrolls away before its load starts drops out of the
///   queue. A load that has started finishes and is cached.
/// - Every load runs in a task the viewer session tracks, so Close waits
///   for it. Read-only: the loader only reads the file.
@MainActor
final class GridThumbnails {
    struct Loaded {
        let image: CGImage?
        let ms: Double
        /// True when the file had no embedded thumbnail and the loader
        /// decoded the whole image instead.
        let fullDecode: Bool
    }

    static let maxConcurrent = 3
    /// ~68 KB each at 160×107 BGRA; 600 ≈ 40 MB.
    static let cacheLimit = 600
    nonisolated static let maxPixelSize = 240

    private let cancel: CancelFlag
    private let track: (@escaping @MainActor () async -> Void) -> Void
    private let onLoaded: (Loaded) -> Void

    private var cache: [String: CGImage] = [:]
    private var cacheOrder: [String] = []
    private var pending: [(key: String, url: URL)] = []
    private var waiters: [String: [CheckedContinuation<CGImage?, Never>]] = [:]
    private var running = 0

    init(cancel: CancelFlag,
         track: @escaping (@escaping @MainActor () async -> Void) -> Void,
         onLoaded: @escaping (Loaded) -> Void) {
        self.cancel = cancel
        self.track = track
        self.onLoaded = onLoaded
    }

    func cached(_ entry: PhotoEntry) -> CGImage? { cache[entry.commonPath] }

    /// The thumbnail, loading it if needed. Returns nil if the cell went away
    /// before the load started, the viewer is closing, or every path failed.
    func image(for entry: PhotoEntry) async -> CGImage? {
        let key = entry.commonPath
        if let hit = cache[key] { return hit }
        guard !cancel.isSet else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if waiters[key] == nil {
                    pending.append((key, entry.previewURL))
                }
                waiters[key, default: []].append(c)
                pump()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.drop(key) }
        }
    }

    /// The cell went away: if its load hasn't started, remove it and answer nil.
    private func drop(_ key: String) {
        guard let i = pending.firstIndex(where: { $0.key == key }) else { return }
        pending.remove(at: i)
        for c in waiters.removeValue(forKey: key) ?? [] { c.resume(returning: nil) }
    }

    private func pump() {
        while running < Self.maxConcurrent, !cancel.isSet, let next = pending.popLast() {
            running += 1
            track { [weak self] in
                let url = next.url
                let loaded = await Task.detached(priority: .userInitiated) { () -> Loaded in
                    let r = ThumbnailLoader.loadInstrumented(from: url, maxPixelSize: GridThumbnails.maxPixelSize)
                    let ms = (r.stats?.readMS ?? 0) + (r.stats?.decodeMS ?? 0)
                    return Loaded(image: r.image, ms: ms, fullDecode: (r.stats?.readMS ?? 0) > 0)
                }.value
                self?.finish(next.key, loaded)
            }
        }
        // Closing: answer everyone still waiting.
        if cancel.isSet {
            for (key, _) in pending { for c in waiters.removeValue(forKey: key) ?? [] { c.resume(returning: nil) } }
            pending.removeAll()
        }
    }

    private func finish(_ key: String, _ loaded: Loaded) {
        running -= 1
        if let image = loaded.image {
            cache[key] = image
            cacheOrder.append(key)
            if cacheOrder.count > Self.cacheLimit {
                cache[cacheOrder.removeFirst()] = nil
            }
        }
        onLoaded(loaded)
        for c in waiters.removeValue(forKey: key) ?? [] { c.resume(returning: loaded.image) }
        pump()
    }
}
