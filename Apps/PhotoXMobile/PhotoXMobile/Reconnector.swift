import Foundation
import Observation
import PhotoXFiles
import PhotoXSMB
import PhotoXSidecar

/// Where sidecars are kept, as reconnecting sees it: a saved server, or a
/// card, drive or share by its volume.
enum StorageKey: Hashable, Sendable {
    case server(UUID)
    case volume(VolumeIdentity)

    init(_ location: SidecarLocation) {
        if let server = SMBLocation(location.folder)?.server { self = .server(server) } else { self = .volume(location.volume) }
    }
}

/// What a look at storage that stopped answering found.
enum ProbeResult: Equatable, Sendable {
    /// It answers: its waiting scores are tried again.
    case back
    /// Not there yet: looked at again later.
    case missing
    /// It answers, but only the user can settle what's there: another
    /// card, another server at the address, a refused sign-in, the folder
    /// gone. Its scores are tried once, to fail with the real reason.
    case needsUser
}

extension SidecarWriteError {
    /// Storage not answering: the folder is gone (a pulled card), or a
    /// read, write or flush failed in a way a retry can fix. PhotoX
    /// reconnects by itself.
    var isConnectionTrouble: Bool {
        switch self {
        case .wrongVolume: true
        // Not a locked or full card, a refused sign-in and the like.
        case .io(let e), .notConfirmed(let e): Self.io(e).isRetryable
        // The bytes read back weren't those written: not for want of a
        // connection.
        case .refused, .readBackMismatch, .notTheSamePhoto: false
        }
    }
}

/// Transparent reconnect (owner, 2026-12-26): storage that stops answering
/// is looked at again by itself, at once, then 2, 4, 8 and 15 s after each
/// look, then every 30 s, and the scores waiting for it are tried again
/// once it answers. An outage starts at the first trouble and ends only
/// once nothing on that storage is left to save by itself (a look that
/// finds it back doesn't end it: a write that still fails keeps its clock).
/// Scores are tried again at most once per look, however often a
/// connection reports in between.
@MainActor @Observable final class Reconnector {
    struct Outage: Equatable {
        /// First trouble: the quiet window and "waiting" count from it.
        var since: ContinuousClock.Instant
        /// A folder on it to look at.
        var folder: URL
        /// Tells this outage's looks from an earlier one's for the storage.
        var generation: Int
        var tries = 0
        var probing = false
        /// What the last look found (nil: none yet).
        var found: ProbeResult?
        /// Its scores were tried again since the last look began.
        var retried = false
        /// Past its quiet first 30 s: its scores show as waiting (amber),
        /// not as saving.
        var loud = false
    }

    static let delays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]
    static let every: Duration = .seconds(30)
    /// How long trouble shows only as saving (owner, 2026-12-26: about 30 s,
    /// some five looks) before the amber banner and Try again.
    static let quiet: Duration = .seconds(30)

    private(set) var outages: [StorageKey: Outage] = [:]
    @ObservationIgnored private var timers: [StorageKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var quietTimers: [StorageKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var generations = 0

    @ObservationIgnored let delays: [Duration]
    @ObservationIgnored let every: Duration
    @ObservationIgnored let quiet: Duration
    @ObservationIgnored let now: @Sendable () -> ContinuousClock.Instant
    /// Looks at storage, off the main thread and off the write queue's I/O
    /// thread (never two at once for one storage).
    @ObservationIgnored let probe: @Sendable (StorageKey, URL) async -> ProbeResult
    /// What's known at once, before any look (another server at the
    /// address: red from the start, never amber first).
    @ObservationIgnored let known: @MainActor (StorageKey) -> ProbeResult?
    /// Tries the storage's waiting scores again (set once the owner can).
    @ObservationIgnored var retry: @MainActor (StorageKey) -> Void

    init(delays: [Duration] = Reconnector.delays, every: Duration = Reconnector.every, quiet: Duration = Reconnector.quiet,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         probe: @escaping @Sendable (StorageKey, URL) async -> ProbeResult,
         known: @escaping @MainActor (StorageKey) -> ProbeResult? = { _ in nil },
         retry: @escaping @MainActor (StorageKey) -> Void = { _ in }) {
        self.delays = delays
        self.every = every
        self.quiet = quiet
        self.now = now
        self.probe = probe
        self.known = known
        self.retry = retry
    }

    /// Still to be saved by the storage itself: a write queued or running
    /// (between tries), or one that failed for want of a connection. A
    /// conflict, or a write that can't succeed (a locked card), waits for
    /// the user, not for the storage.
    nonisolated static func keepsOutage(_ status: SidecarWriteQueue.Status) -> Bool {
        switch status {
        case .pending, .slow: true
        case .failed(let error, _): error.isConnectionTrouble
        case .written, .changedElsewhere, .leftover: false
        }
    }

    /// A write that isn't answering, or failed for want of a connection.
    nonisolated static func startsOutage(_ status: SidecarWriteQueue.Status) -> Bool {
        switch status {
        case .slow: true
        case .failed(let error, _): error.isConnectionTrouble
        default: false
        }
    }

    /// A write's new status on `key`: starts an outage at the first trouble,
    /// ends it once nothing on the storage is left to save by itself.
    /// `unsettled`: the storage's statuses now (looked through only when
    /// this one could end it).
    func noted(_ status: SidecarWriteQueue.Status, at location: SidecarLocation, on key: StorageKey,
               unsettled: [SidecarLocation: SidecarWriteQueue.Status]) {
        if outages[key] != nil {
            guard !Self.keepsOutage(status) else { return }
            if !unsettled.values.contains(where: Self.keepsOutage) { end(key) }
            return
        }
        guard Self.startsOutage(status) else { return }
        generations += 1
        let generation = generations
        outages[key] = Outage(since: now(), folder: location.folder, generation: generation, found: known(key), loud: quiet <= .zero)
        if quiet > .zero {
            quietTimers[key] = Task { [weak self, quiet] in
                try? await Task.sleep(for: quiet)
                guard !Task.isCancelled, let self, self.outages[key]?.generation == generation else { return }
                self.outages[key]?.loud = true
            }
        }
        attempt(key)
    }

    /// Whether `key`'s trouble is still in its quiet first 30 s (shown as
    /// saving).
    func isQuiet(_ key: StorageKey) -> Bool {
        guard let outage = outages[key] else { return false }
        return !outage.loud
    }

    /// Whether PhotoX is reconnecting to `key` by itself (not when the last
    /// look found something only the user can settle).
    func reconnecting(_ key: StorageKey) -> Bool {
        guard let outage = outages[key] else { return false }
        return outage.found != .needsUser
    }

    /// A connection to `key` worked (a write's own, say): its scores are
    /// tried again now, once until the next look.
    func answered(_ key: StorageKey) {
        guard let outage = outages[key], !outage.retried else { return }
        outages[key]?.retried = true
        // Something only the user can settle stays so until a look finds
        // otherwise (a write's own connect says nothing about the folder).
        if outage.found != .needsUser { outages[key]?.found = .back }
        retry(key)
    }

    /// Looks at every storage again now, its schedule starting over
    /// (back in the foreground, the network changed, the user's Try again).
    func tryAll(where include: (StorageKey) -> Bool = { _ in true }) {
        // One looking now (maybe hung) is left to finish.
        for (key, outage) in outages where include(key) && !outage.probing {
            outages[key]?.tries = 0
            attempt(key)
        }
    }

    /// Its waiting scores were discarded (a server removed): nothing to
    /// reconnect for.
    func forget(_ key: StorageKey) { end(key) }

    /// How long to wait after look number `tries` (1: the first).
    func wait(after tries: Int) -> Duration {
        tries >= 1 && tries <= delays.count ? delays[tries - 1] : every
    }

    private func end(_ key: StorageKey) {
        outages[key] = nil
        timers.removeValue(forKey: key)?.cancel()
        quietTimers.removeValue(forKey: key)?.cancel()
    }

    private func attempt(_ key: StorageKey) {
        guard var outage = outages[key], !outage.probing else { return }
        timers.removeValue(forKey: key)?.cancel()
        outage.probing = true
        outage.tries += 1
        outage.retried = false
        outages[key] = outage
        let folder = outage.folder, generation = outage.generation
        Task { [weak self, probe] in
            let found = await probe(key, folder)
            self?.probed(key, found, generation: generation)
        }
    }

    private func probed(_ key: StorageKey, _ found: ProbeResult, generation: Int) {
        // An earlier outage's look: this one has its own.
        guard var outage = outages[key], outage.generation == generation else { return }
        let before = outage.found
        outage.probing = false
        outage.found = found
        var tryNow = false
        switch found {
        case .back: tryNow = !outage.retried
        // Tried once, to fail with the real reason (a sign-in, the folder
        // gone); not again while that's what it finds.
        case .needsUser: tryNow = before != .needsUser && !outage.retried
        case .missing: break
        }
        if tryNow { outage.retried = true }
        outages[key] = outage
        if tryNow { retry(key) }
        schedule(key)
    }

    private func schedule(_ key: StorageKey) {
        guard let outage = outages[key] else { return }
        let wait = wait(after: outage.tries)
        timers[key]?.cancel()
        timers[key] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.attempt(key)
        }
    }
}

/// Looks at a card, drive or Files share that stopped answering: is the
/// folder there, on the same volume? Read-only, off the main thread.
/// What it can't see under iOS's sandbox (a card or share back under a new
/// path, a folder renamed on a card still in) stays "missing": the amber
/// text says to open the folder again if it's connected and still waits.
/// `access`: the picked folder that grants access to `folder` (nil: itself).
enum LocalProbe {
    nonisolated static func look(_ fs: any SidecarFileSystem, folder: URL, volume: VolumeIdentity, access: URL? = nil) async -> ProbeResult {
        let root = access ?? folder
        return await BlockingIO.run {
            // The queue gives up its access to folders it can't write now.
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            return found(fs, folder: folder, volume: volume)
        }
    }

    nonisolated static func found(_ fs: any SidecarFileSystem, folder: URL, volume: VolumeIdentity) -> ProbeResult {
        do {
            // Another card in the slot: only the user can settle it.
            return try fs.volumeIdentity(of: folder) == volume ? .back : .needsUser
        } catch {
            // There, but no longer readable by PhotoX (its access lapsed):
            // only opening the folder again grants it.
            return error.code == EPERM || error.code == EACCES ? .needsUser : .missing
        }
    }
}
