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
    /// Least recently used first.
    private var cacheOrder: [String] = []
    /// Photos whose thumbnail failed: not retried every time the cell reappears.
    private var failed: Set<String> = []
    private var pending: [(key: String, url: URL)] = []
    /// Per photo, each waiting cell with its own id, so one cell going away
    /// doesn't answer another cell showing the same photo.
    private var waiters: [String: [(id: UUID, c: CheckedContinuation<CGImage?, Never>)]] = [:]
    private var running = 0

    /// A thumbnail load is reading the drive right now.
    var isBusy: Bool { running > 0 }

    init(cancel: CancelFlag,
         track: @escaping (@escaping @MainActor () async -> Void) -> Void,
         onLoaded: @escaping (Loaded) -> Void) {
        self.cancel = cancel
        self.track = track
        self.onLoaded = onLoaded
    }

    func cached(_ entry: PhotoEntry) -> CGImage? {
        let key = entry.commonPath
        guard let hit = cache[key] else { return nil }
        touch(key)
        return hit
    }

    private func touch(_ key: String) {
        if let i = cacheOrder.lastIndex(of: key) { cacheOrder.remove(at: i) }
        cacheOrder.append(key)
    }

    /// The thumbnail, loading it if needed. Returns nil if the cell went away
    /// before the load started, the viewer is closing, or every path failed.
    func image(for entry: PhotoEntry) async -> CGImage? {
        let key = entry.commonPath
        if let hit = cached(entry) { return hit }
        guard !cancel.isSet, !failed.contains(key) else { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                if waiters[key] == nil {
                    pending.append((key, entry.previewURL))
                }
                waiters[key, default: []].append((id, c))
                pump()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.drop(id, key) }
        }
    }

    /// One cell went away: answer it nil. If no other cell waits for that
    /// photo and its load hasn't started, take it off the queue.
    private func drop(_ id: UUID, _ key: String) {
        guard var list = waiters[key], let i = list.firstIndex(where: { $0.id == id }) else { return }
        list.remove(at: i).c.resume(returning: nil)
        if list.isEmpty {
            waiters[key] = nil
            pending.removeAll { $0.key == key }
        } else {
            waiters[key] = list
        }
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
            for (key, _) in pending { for w in waiters.removeValue(forKey: key) ?? [] { w.c.resume(returning: nil) } }
            pending.removeAll()
        }
    }

    private func finish(_ key: String, _ loaded: Loaded) {
        running -= 1
        if let image = loaded.image {
            cache[key] = image
            touch(key)
            if cacheOrder.count > Self.cacheLimit {
                cache[cacheOrder.removeFirst()] = nil
            }
        } else {
            failed.insert(key)
        }
        onLoaded(loaded)
        for w in waiters.removeValue(forKey: key) ?? [] { w.c.resume(returning: loaded.image) }
        pump()
    }
}
