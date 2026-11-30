import BackgroundTasks
import CoreGraphics
import Foundation
import ImageIO

/// The read work behind tests 13 and 14. Everything here only reads the
/// picked folder: listing, `FileHandle(forReadingFrom:)` and decoders.
enum M3Runner {
    static let imageExtensions: Set<String> = ["arw", "hif", "heif", "heic", "jpg", "jpeg"]

    /// Image files in `folder`, sorted by name.
    nonisolated static func images(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && imageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted()
            .map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// A read-only handle whose reads skip the file cache where iOS allows
    /// it (F_NOCACHE), so they reach the drive.
    nonisolated static func openUncached(_ url: URL) throws -> FileHandle {
        let handle = try FileHandle(forReadingFrom: url)
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        return handle
    }

    /// Reads 256 KB at `offset` through `handle`: "ok" or the error codes.
    nonisolated static func readHead(_ handle: FileHandle, at offset: UInt64 = 0) -> String {
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: 256 * 1024) ?? Data()
            return data.isEmpty ? "empty" : "ok"
        } catch {
            return FolderStore.describe(error)
        }
    }

    /// Reads a whole file in 1 MB chunks, past the file cache where iOS
    /// allows it, so a pulled card fails instead of being served from RAM.
    /// Returns the bytes read.
    nonisolated static func readWhole(_ url: URL, cancel: CancelFlag) throws -> Int {
        try readWholeData(url, cancel: cancel).count
    }

    nonisolated static func readWholeData(_ url: URL, cancel: CancelFlag) throws -> Data {
        let handle = try openUncached(url)
        defer { try? handle.close() }
        var data = Data()
        while !cancel.isSet, let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            data.append(chunk)
        }
        return data
    }

    /// The saved bookmark resolved again, access released at once: "ok" or
    /// the error codes.
    nonisolated static func resolveOnce(_ folder: SavedFolder) -> String {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil,
                              bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else { return "access-denied" }
            url.stopAccessingSecurityScopedResource()
            return stale ? "ok-stale" : "ok"
        } catch {
            return FolderStore.describe(error)
        }
    }

    // MARK: - Test 14

    /// What the pull loop is doing right now, for the stuck-read watchdog.
    final class Live: @unchecked Sendable {
        private let lock = NSLock()
        private var step: (name: String, since: Date)?
        func begin(_ name: String) { lock.withLock { step = (name, .now) } }
        func end() { lock.withLock { step = nil } }
        var current: (name: String, seconds: Double)? {
            lock.withLock { step.map { ($0.name, Date().timeIntervalSince($0.since)) } }
        }
    }

    /// Reads the files over and over (every fifth RAW through Core Image,
    /// which reads the file itself) until the first error, Close, or
    /// `limit` seconds. The crash marker names the step in progress.
    nonisolated static func pull(_ files: [URL], cancel: CancelFlag, live: Live, log: M3Log,
                                 limit: TimeInterval = 180) async -> PullResult {
        let start = Date()
        var result = PullResult(at: start, seconds: 0, files: 0, megabytes: 0, longestStepSeconds: 0, outcome: "stopped")
        var bytes = 0
        var i = 0
        while !cancel.isSet, !files.isEmpty {
            if Date().timeIntervalSince(start) > limit {
                result.outcome = "no pull (\(Int(limit / 60)) min)"
                break
            }
            let url = files[i % files.count]
            i += 1
            let raw = url.pathExtension.lowercased() == "arw" && i % 5 == 0
            let step = raw ? "RAW decode" : "read"
            log.setMarker("pull test: \(step)")
            live.begin(step)
            let t = Date()
            do {
                if raw {
                    _ = try await RAWCoreImageDecoder().decode(url: url)
                } else {
                    bytes += try readWhole(url, cancel: cancel)
                }
            } catch {
                result.errorStep = step
                result.error = FolderStore.describe(error)
                result.errorAfterSeconds = round1(Date().timeIntervalSince(start))
                result.outcome = "error"
            }
            live.end()
            result.longestStepSeconds = max(result.longestStepSeconds, round1(Date().timeIntervalSince(t)))
            if result.error != nil { break }
            result.files += 1
        }
        log.clearMarker()
        result.seconds = round1(Date().timeIntervalSince(start))
        result.megabytes = round1(Double(bytes) / 1e6)
        return result
    }

    // MARK: - Test 13b

    static let continuedIdentifier = "dev.frostman.PhotoXProbe.backgroundRead"

    /// Holds the system's task object across threads.
    final class TaskBox: @unchecked Sendable {
        let task: BGContinuedProcessingTask
        /// Set by the expiration handler, installed as soon as the task arrives.
        let expired = CancelFlag()
        init(_ task: BGContinuedProcessingTask) {
            self.task = task
            let expired = expired
            task.expirationHandler = { expired.set() }
        }
    }

    /// Hands the task from the scheduler's launch handler to the waiting
    /// test, exactly once. Each wait gets a ticket, so a late timeout from
    /// an earlier test can't end a later one. A task that arrives with
    /// nobody waiting is ended at once.
    final class Handoff: @unchecked Sendable {
        enum Outcome: Sendable {
            case started(TaskBox)
            /// Submission failed: error domain + code.
            case refused(String)
            /// Accepted, but no task arrived within the wait.
            case noTask
        }

        private let lock = NSLock()
        private var waiting: CheckedContinuation<Outcome, Never>?
        private var ticket = 0

        func wait(_ c: CheckedContinuation<Outcome, Never>) -> Int {
            lock.withLock {
                ticket += 1
                waiting = c
                return ticket
            }
        }

        /// The system started the task.
        func deliver(_ box: TaskBox) {
            if let c = take(nil) {
                c.resume(returning: .started(box))
            } else {
                box.task.setTaskCompleted(success: false)
            }
        }

        /// Submission failed or timed out: resume the waiter for `ticket`.
        func giveUp(_ ticket: Int, _ outcome: Outcome) {
            take(ticket)?.resume(returning: outcome)
        }

        private func take(_ ticket: Int?) -> CheckedContinuation<Outcome, Never>? {
            lock.withLock {
                guard ticket == nil || ticket == self.ticket else { return nil }
                defer { waiting = nil }
                return waiting
            }
        }
    }

    static let handoff = Handoff()
    @MainActor private static var registered: Bool?

    /// Registers the launch handler once per launch (a second registration
    /// of the same identifier is an error).
    @MainActor static func registerOnce() -> Bool {
        if let registered { return registered }
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: continuedIdentifier, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            M3Runner.handoff.deliver(TaskBox(task))
        }
        registered = ok
        return ok
    }

    /// Whether the app is in the background, set from the main thread.
    final class BackgroundFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set(_ v: Bool) { lock.withLock { value = v } }
        var isSet: Bool { lock.withLock { value } }
    }

    /// Reads every file (past the file cache) and decodes its embedded
    /// thumbnail, pass after pass, for up to `limit` seconds, reporting
    /// progress to the system. The caller saves the result, releases the
    /// folder and only then ends the task (`box.task.setTaskCompleted`).
    nonisolated static func continued(_ box: TaskBox, files: [URL], cancel: CancelFlag, background: BackgroundFlag,
                                       into result: ContinuedResult, limit: TimeInterval = 120) -> ContinuedResult {
        var result = result
        let task = box.task
        let expired = box.expired
        task.progress.totalUnitCount = Int64(limit)
        let start = Date()
        var lastTitle = start
        var i = 0
        while !cancel.isSet, !expired.isSet, !files.isEmpty, Date().timeIntervalSince(start) < limit {
            let url = files[i % files.count]
            if i % files.count == 0 { result.rounds += 1 }
            i += 1
            let t = Date()
            if let data = try? readWholeData(url, cancel: cancel),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                   kCGImageSourceThumbnailMaxPixelSize: 320,
               ] as CFDictionary) != nil {
                result.files += 1
            } else {
                result.errors += 1
            }
            if background.isSet {
                result.filesInBackground += 1
                result.secondsInBackground += Date().timeIntervalSince(t)
            }
            task.progress.completedUnitCount = Int64(Date().timeIntervalSince(start))
            if Date().timeIntervalSince(lastTitle) > 5 {
                lastTitle = .now
                task.updateTitle("PhotoX Probe", subtitle: "\(result.files) files read")
            }
        }
        result.expired = expired.isSet
        result.seconds = round1(Date().timeIntervalSince(start))
        result.secondsInBackground = round1(result.secondsInBackground)
        result.outcome = expired.isSet ? "expired" : (cancel.isSet ? "stopped" : "done")
        task.progress.completedUnitCount = task.progress.totalUnitCount
        return result
    }

    nonisolated static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }

    /// Scheduler errors by name, so a refusal reads without a lookup.
    nonisolated static func describeSchedulerError(_ error: Error) -> String {
        let e = error as NSError
        guard e.domain == BGTaskScheduler.errorDomain else { return FolderStore.describe(error) }
        let name = switch BGTaskScheduler.Error.Code(rawValue: e.code) {
        case .unavailable: "unavailable"
        case .tooManyPendingTaskRequests: "too many pending"
        case .notPermitted: "not permitted (Info.plist or background mode)"
        case .immediateRunIneligible: "can't run now"
        default: "code \(e.code)"
        }
        return "BGTaskScheduler \(name)"
    }
}
