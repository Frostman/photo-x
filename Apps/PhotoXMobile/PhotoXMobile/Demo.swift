import Foundation
import PhotoXDemo
import PhotoXFiles

/// Where the demo shoot lives on this device: generated once into Caches
/// (the system may clear it; then it's made again on the next run), and
/// copied fresh into the temp folder for each run, so a run starts with no
/// ratings and its ratings go with it. All inside the app's own storage,
/// nowhere near the user's photos (invariant 5).
enum DemoStore {
    /// The generated shoot, by generator version (a new version makes a new one).
    static var cache: URL {
        URL.cachesDirectory.appending(path: "PhotoXDemo/shoot-\(DemoShoot.version)", directoryHint: .isDirectory)
    }

    /// Each run's copy goes in here.
    static var sessions: URL {
        FileManager.default.temporaryDirectory.appending(path: "PhotoXDemo", directoryHint: .isDirectory)
    }

    /// A new run's folder (not made yet): registered as live before
    /// `prepare` makes it, so no cleanup takes it meanwhile.
    static func newSessionURL() -> URL {
        sessions.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    /// One window at a time makes the shoot; the others wait and reuse it.
    private static let generating = NSLock()

    /// Fills `session` with a fresh copy of the demo shoot, generating the
    /// shoot first if this device doesn't have it (`progress` gets photos
    /// made, total). Blocking: call off the main actor.
    static func prepare(_ session: URL, progress: ((Int, Int) -> Void)? = nil) throws(DemoShoot.Failure) {
        guard isSession(session) else { throw DemoShoot.Failure("not a demo run's folder") }
        let fm = FileManager.default
        let shoot = cache
        generating.lock()
        defer { generating.unlock() }
        if !isComplete(shoot) {
            let parent = shoot.deletingLastPathComponent()
            // Older versions, a half-purged shoot, builds a crash cut short.
            for old in (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent.hasPrefix("shoot-") || old.lastPathComponent.hasPrefix(".building-") {
                try? fm.removeItem(at: old)
            }
            // Made under a temporary name and renamed when complete, so a
            // run cut short never leaves half a shoot to be reused.
            let building = parent.appending(path: ".building-\(UUID().uuidString)", directoryHint: .isDirectory)
            try DemoShoot.write(into: building, progress: progress)
            do {
                try fm.moveItem(at: building, to: shoot)
            } catch {
                try? fm.removeItem(at: building)
                throw DemoShoot.Failure("couldn't keep the demo shoot")
            }
        }
        do {
            try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
            // A copy on the same volume is a clone: instant, no extra space.
            try fm.copyItem(at: shoot, to: session)
        } catch {
            try? fm.removeItem(at: session)
            throw DemoShoot.Failure("couldn't copy the demo shoot")
        }
    }

    /// Every file is there: photos, RAWs and starting sidecars (the system
    /// may purge part of Caches).
    private static func isComplete(_ shoot: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: shoot.path)) ?? []
        return names.count == DemoShoot.fileCount
    }

    /// Whether `url` is one run's copy of the demo shoot.
    static func isSession(_ url: URL) -> Bool {
        // Only ever a file on this device (never a server's folder: ending a
        // demo throws its folder's waiting changes away).
        guard url.isFileURL else { return false }
        // The whole path first (so `runs/.` or `runs/x/..` aren't runs), then its parent.
        let path = DemoShoot.canonicalPath(url)
        return (path as NSString).deletingLastPathComponent == DemoShoot.canonicalPath(sessions)
            && !(path as NSString).lastPathComponent.hasPrefix(".")
    }

    /// Runs' copies on disk.
    static func sessionsOnDisk() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? []
    }

    /// Deletes one run's copy (and nothing that isn't one). Blocking.
    static func remove(_ session: URL) {
        guard isSession(session) else { return }
        try? FileManager.default.removeItem(at: session)
    }
}
