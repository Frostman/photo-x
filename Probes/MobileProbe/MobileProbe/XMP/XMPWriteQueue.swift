import Foundation
import ImageIO
import Observation
import UIKit

/// The viewer's XMP writes, for a folder whose "Write XMP" switch is on.
/// A small version of the Mac app's `XMPWriteCoordinator`: one write at a
/// time for the whole folder (gentlest on the card; culling makes one
/// rating at a time anyway), photos in the order they were rated, the
/// latest rating wins when one photo gets several quickly,
/// up to 3 tries, and failures stay listed until a later write of the same
/// photo succeeds. The list is saved in the app's storage on every change
/// and shown on the main screen (`XMPUnsaved`); Done retries every failure
/// once more. While writes are pending the app asks iOS for background
/// time, so going Home doesn't freeze a write halfway. Never a
/// fire-and-forget write.
///
/// Each write: read the current XMP past the file cache (only a missing
/// file counts as "no XMP"), make the smallest text edit
/// (`XMPEdit.patched`), check it (`XMPEdit.problem`), write it with
/// `XMPFileWrite` `.tempRename` on the drive the folder was opened on, and
/// read it back.
@MainActor
@Observable
final class XMPWriteQueue {
    struct Failure: Identifiable, Sendable {
        let id = UUID()
        let entry: PhotoEntry
        let rating: Int?
        let reason: String
        var stem: String { entry.stem }
    }

    let drive: XMPFileWrite.Drive
    private(set) var failures: [Failure] = []
    private(set) var written = 0
    /// Ratings that changed nothing on disk (already in the file).
    private(set) var unchanged = 0
    private(set) var writeMs: [Double] = []
    /// F_FULLFSYNC unavailable (plain fsync used), and folder flushes that failed.
    private(set) var flushFallbacks = 0
    private(set) var folderSyncFailures = 0
    /// Photos written (or already right) in this session.
    private(set) var succeeded: Set<String> = []
    /// Called after every write's outcome (to save the unsaved list).
    var onChange: (() -> Void)?
    private var closed = false
    /// The rating being written right now (still "pending" until its outcome).
    private var inFlight: (entry: PhotoEntry, rating: Int?)?
    private var background = UIBackgroundTaskIdentifier.invalid

    private var latest: [String: (entry: PhotoEntry, rating: Int?)] = [:]
    /// Photos waiting, oldest first; each appears once.
    private var order: [String] = []
    private var working = false

    nonisolated static let method = XMPFileWrite.Method.tempRename

    init(drive: XMPFileWrite.Drive) {
        self.drive = drive
    }

    var busy: Bool { working }

    /// Queues `rating` (-1 rejected, 1…5 stars, nil none) for `entry`.
    func set(_ rating: Int?, for entry: PhotoEntry) {
        guard !closed else {
            record(.failed("not written: the viewer was closing"), entry: entry, rating: rating)
            return
        }
        enqueue(rating, entry)
    }

    /// Ratings queued but not written yet (saved with the failures, so a
    /// kill before they're written still leaves a record).
    var pending: [(entry: PhotoEntry, rating: Int?)] {
        // A newer rating for the photo being written replaces it.
        let queued = order.compactMap { latest[$0] }
        guard let inFlight, latest[inFlight.entry.stem] == nil else { return queued }
        return [inFlight] + queued
    }

    private func enqueue(_ rating: Int?, _ entry: PhotoEntry) {
        if latest.updateValue((entry, rating), forKey: entry.stem) == nil { order.append(entry.stem) }
        onChange?()
        guard !working else { return }
        working = true
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "XMP writes") { [weak self] in
                MainActor.assumeIsolated { self?.endBackground() }
            }
        }
        Task { await self.drain() }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func record(_ outcome: Outcome, entry: PhotoEntry, rating: Int?) {
        let stem = entry.stem
        switch outcome {
        case .written(let ms, let fallback, let folderFailed):
            written += 1
            writeMs.append(ms)
            if fallback { flushFallbacks += 1 }
            if folderFailed { folderSyncFailures += 1 }
            succeeded.insert(stem)
            failures.removeAll { $0.stem == stem }
        case .unchanged:
            unchanged += 1
            succeeded.insert(stem)
            failures.removeAll { $0.stem == stem }
        case .failed(let reason):
            succeeded.remove(stem)
            failures.removeAll { $0.stem == stem }
            failures.append(Failure(entry: entry, rating: rating, reason: reason))
        }
        onChange?()
    }

    private func drain() async {
        let drive = self.drive
        while !order.isEmpty {
            let stem = order.removeFirst()
            guard let next = latest.removeValue(forKey: stem) else { continue }
            inFlight = next
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.apply(next.rating, to: next.entry, drive: drive)
            }.value
            inFlight = nil
            record(outcome, entry: next.entry, rating: next.rating)
        }
        working = false
        endBackground()
    }

    /// Done: waits for every queued write, then tries each failed one once
    /// more. Returns with nothing in flight.
    func finish() async {
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        for f in failures where latest[f.stem] == nil && Self.worthRetrying(f.reason) { enqueue(f.rating, f.entry) }
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        closed = true
    }

    /// Failures a second try can't fix: refused edits, another drive, leftovers.
    nonisolated static func worthRetrying(_ reason: String) -> Bool {
        !(reason.hasPrefix("not written") || reason.hasPrefix("refused") || reason == XMPFileWrite.leftoverMessage)
    }

    enum Outcome: Sendable {
        case written(ms: Double, flushFallback: Bool, folderSyncFailed: Bool)
        case unchanged
        case failed(String)
    }

    nonisolated static func apply(_ rating: Int?, to entry: PhotoEntry, drive: XMPFileWrite.Drive,
                                  method: XMPFileWrite.Method = method) -> Outcome {
        let url = entry.xmpURL
        var lastError = "not tried"
        for attempt in 0 ..< 3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: attempt == 1 ? 0.2 : 0.6) }
            let original: Data?
            do {
                original = try XMPFileWrite.read(url, drive: drive)
            } catch is XMPFileWrite.DriveChanged {
                // Card pulled or swapped: no point retrying.
                return .failed("refused: the folder is gone or no longer on the same drive")
            } catch {
                lastError = "couldn't read the existing XMP (\(FolderStore.describe(error)))"
                continue
            }
            let updated: Data
            do {
                guard let new = try XMPEdit.patched(original, rating: rating) else { return .unchanged }
                updated = new
            } catch {
                return .failed("not written: \(error)")
            }
            if let problem = XMPEdit.problem(original: original, updated: updated, rating: rating) {
                return .failed("not written: \(problem)")
            }
            let result = XMPFileWrite.write(updated, to: url, method: method, drive: drive, replacing: original != nil)
            if result.leftover { return .failed(result.error ?? "leftover temp file") }
            guard result.ok else {
                lastError = result.error ?? "write failed"
                if lastError.hasPrefix("refused") { return .failed(lastError) }
                continue
            }
            guard (try? XMPFileWrite.readBack(url, drive: drive)) == updated else {
                lastError = "written, but reading it back gave different bytes"
                continue
            }
            return .written(ms: result.ms, flushFallback: result.fullSyncFallback, folderSyncFailed: result.folderSyncFailed)
        }
        return .failed(lastError)
    }

    /// Ratings already in the folder's sidecars, by `commonPath`, clamped to
    /// -1…5, and the photos whose XMP couldn't be read or parsed (culling
    /// them is blocked: their real rating is unknown). Read-only; stops at
    /// `cancel`.
    nonisolated static func existingRatings(_ entries: [PhotoEntry], drive: XMPFileWrite.Drive, cancel: CancelFlag)
        -> (ratings: [String: Int], unreadable: Set<String>) {
        var ratings: [String: Int] = [:]
        var unreadable: Set<String> = []
        for entry in entries where !cancel.isSet {
            do {
                guard let data = try XMPFileWrite.read(entry.xmpURL, drive: drive) else { continue }
                guard let metadata = CGImageMetadataCreateFromXMPData(data as CFData) else {
                    unreadable.insert(entry.commonPath)
                    continue
                }
                if let r = XMPEdit.readRating(metadata) {
                    if r != 0 { ratings[entry.commonPath] = min(max(r, -1), 5) }
                } else if XMPEdit.has(metadata, "xmp:Rating") {
                    // A rating that isn't a whole number: unknown, so not rated over.
                    unreadable.insert(entry.commonPath)
                }
            } catch {
                unreadable.insert(entry.commonPath)
            }
        }
        return (ratings, unreadable)
    }

    var summary: XMPViewerWrites {
        XMPViewerWrites(written: written, unchanged: unchanged, failed: failures.count,
                        writeMs: Stats(writeMs), flushFallbacks: flushFallbacks,
                        folderSyncFailures: folderSyncFailures,
                        reasons: Array(Set(failures.map(\.reason))).sorted())
    }
}

/// The viewer's XMP writes, for the report. Reasons hold no names.
struct XMPViewerWrites: Codable, Sendable {
    var written: Int
    var unchanged: Int
    var failed: Int
    var writeMs: Stats
    var flushFallbacks: Int
    var folderSyncFailures: Int
    var reasons: [String]
}

/// Ratings the viewer couldn't write, kept in the app's own storage
/// (Application Support) and shown on the main screen until cleared, so a
/// failed decision outlives the viewer and the app.
struct XMPUnsaved: Codable, Sendable, Identifiable {
    var id: String { (volume ?? "?") + "/" + folderHash + "/" + stem }
    /// Volume UUID hash: the same folder layout on another card is another list.
    let volume: String?
    let folderHash: String
    let stem: String
    let rating: Int?
    let reason: String
    let at: Date

    static let url = URL.applicationSupportDirectory.appending(path: "PhotoXProbe/xmp-unsaved.json")

    static func load() -> [XMPUnsaved] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let list = try? dec.decode([XMPUnsaved].self, from: data) { return list }
        // Another build's format: keep a copy rather than lose the list.
        try? data.write(to: url.deletingPathExtension().appendingPathExtension("unreadable.json"))
        return []
    }

    static func save(_ list: [XMPUnsaved]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try? enc.encode(list).write(to: url, options: .atomic)
    }
}
