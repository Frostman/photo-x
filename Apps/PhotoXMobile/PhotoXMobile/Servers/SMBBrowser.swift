import Foundation
import Observation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSMB

/// A place on a server: a share and a path inside it ("" for its top level).
struct SMBPlace: Hashable, Sendable {
    var share: String
    var path: String

    /// The folder's own name (the share's at its top level).
    var name: String { path.split(separator: "/").last.map(String.init) ?? share }

    func child(_ name: String) -> SMBPlace {
        SMBPlace(share: share, path: path.isEmpty ? name : "\(path)/\(name)")
    }

    /// "share › a › b".
    var trail: String { ([share] + path.split(separator: "/").map(String.init)).joined(separator: " › ") }
}

/// What a folder holds, one level down: photos (a RAW and its HIF/JPG are
/// one photo), folders, and other files.
struct SMBFolderSummary: Equatable, Sendable {
    var photos = 0
    /// MP4s, but not a clip's proxy.
    var videos = 0
    var folders = 0
    var otherFiles = 0

    static func of(_ entries: [SMBEntry]) -> SMBFolderSummary {
        var summary = SMBFolderSummary()
        var stems = Set<String>()
        let clips = Set(entries.compactMap { entry -> String? in
            if !entry.isDirectory, SMBBrowser.listed(entry.name), case .video(let stem)? = ClipFileName(entry.name) { stem.lowercased() } else { nil }
        })
        summary.videos = clips.count { ClipFileName.proxied(by: $0).map { !clips.contains($0) } ?? true }
        for entry in entries where SMBBrowser.listed(entry.name) {
            if entry.isDirectory {
                summary.folders += 1
            } else if case .video? = ClipFileName(entry.name) {
                continue
            } else if case .thumbnail(let clip)? = ClipFileName(entry.name), clips.contains(clip.lowercased()) {
                summary.otherFiles += 1
            } else if SMBSupport.isPhoto(entry.name) {
                let name = entry.name
                stems.insert(String(name[..<(name.lastIndex(of: ".") ?? name.endIndex)]).lowercased())
            } else {
                summary.otherFiles += 1
            }
        }
        summary.photos = stems.count
        return summary
    }

    /// "2 folders · 860 photos", "1 photo · 3 videos", "3 files", "Empty".
    var text: String {
        var parts: [String] = []
        if folders > 0 { parts.append(folders == 1 ? "1 folder" : "\(folders.formatted()) folders") }
        if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos.formatted()) photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos.formatted()) videos") }
        if parts.isEmpty, otherFiles > 0 { parts.append(otherFiles == 1 ? "1 file" : "\(otherFiles.formatted()) files") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: " · ")
    }
}

/// Browsing a saved server like Files (mockups SV4–SV5, SR17): the server's
/// shares, then folder by folder. It lists folders and never writes, renames
/// or removes anything; the one exception is **New Folder**
/// (`SMBFolderListing.makeFolder`), which makes one empty folder the user
/// named and never replaces one. Each share gets a small pool of its own (the folder's
/// listing on one connection, its subfolders counted on the others), made
/// when the share is first opened and closed with the browser. The blocking
/// SMB calls run on `BlockingIO`'s threads, never Swift's shared pool.
@MainActor @Observable
final class SMBBrowser: Identifiable {
    nonisolated let id = UUID()
    /// Host, port, user and domain; its share isn't used.
    let base: SMBServer
    private let password: String
    /// The saved server's pinned ID: another server at its address is
    /// refused (nil before its first connection).
    let expectedServerGuid: String?

    enum SharesState: Equatable {
        case loading
        case loaded(shares: [SMBShare], info: SMBSessionInfo, ms: Double)
        case failed(String)
    }
    private(set) var shares: SharesState = .loading
    /// Why listing the shares failed (a saved server's page offers Sign In
    /// for a refused password, and its row is told).
    @ObservationIgnored private(set) var sharesError: SMBError?
    @ObservationIgnored private var loadingShares = false

    /// Connections per share: one lists the folder, the rest count its
    /// subfolders.
    nonisolated static let poolSize = 4
    // Not observed: views read them while they're filled in.
    @ObservationIgnored private var pools: [String: SMBPool] = [:]
    /// Folders listed while browsing, so Back shows them again at once.
    @ObservationIgnored private var listings: [SMBPlace: SMBFolderListing] = [:]
    @ObservationIgnored private(set) var closed = false

    init(base: SMBServer, password: String, expectedServerGuid: String? = nil) {
        self.base = base
        self.password = password
        self.expectedServerGuid = expectedServerGuid
    }

    /// Shown while browsing: not hidden (".…"), and not the Synology's
    /// per-folder thumbnail store.
    nonisolated static func listed(_ name: String) -> Bool {
        !name.hasPrefix(".") && name != "@eaDir"
    }

    /// New Folder's name as typed, trimmed; nil if PhotoX couldn't open it,
    /// browsing wouldn't show it (".…", "@eaDir"), or a server would refuse
    /// or change it (`* ? " < > |`, control characters, a trailing dot).
    nonisolated static func newFolderName(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard openable(name), listed(name), name.utf16.count <= 255, !name.hasSuffix("."),
              !name.unicodeScalars.contains(where: { "*?\"<>|".unicodeScalars.contains($0) || CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return name
    }

    /// New Folder in `listing`'s folder; the row for that folder one level
    /// up (if listed) counts the new one, so Back shows it.
    func makeFolder(named name: String, in listing: SMBFolderListing) async -> Result<SMBPlace, SMBError> {
        let place = listing.place
        let outcome = await listing.makeFolder(named: name, pool(for: place.share))
        if case .success = outcome, !place.path.isEmpty {
            let parentPath = place.path.split(separator: "/").dropLast().joined(separator: "/")
            listings[SMBPlace(share: place.share, path: parentPath)]?.folderGained(place.name)
        }
        return outcome
    }

    /// A name PhotoX can open as part of a path: `cleanPath` keeps it as it
    /// is (no ".", "..", "\\", ":", NUL, and no spaces at either end).
    nonisolated static func openable(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && SMBSupport.cleanPath(name) == name
    }

    /// What a load did: listed just now, failed just now, or nothing (it
    /// had the listing, or one was already under way).
    enum LoadOutcome {
        case listed(SMBSessionInfo)
        case failed(SMBError)
        case unchanged
    }

    @discardableResult
    func loadShares() async -> LoadOutcome {
        if case .loaded = shares { return .unchanged }
        guard !loadingShares, !closed else { return .unchanged }
        loadingShares = true
        defer { loadingShares = false }
        shares = .loading
        let base = base, password = password, expected = expectedServerGuid
        let outcome = await BlockingIO.run { () -> Result<([SMBShare], SMBSessionInfo, Double), SMBError> in
            let start = ProcessInfo.processInfo.systemUptime
            do throws(SMBError) {
                let (shares, info) = try SMBConnection.shares(of: base, password: password)
                if let expected, info.serverGuid != expected {
                    throw SMBError(operation: "connect", name: "", code: ENODEV, message: SMBConnection.notTheSameServer)
                }
                return .success((shares, info, (ProcessInfo.processInfo.systemUptime - start) * 1000))
            } catch {
                return .failure(error)
            }
        }
        guard !closed else { return .unchanged }
        switch outcome {
        case .success(let (list, info, ms)):
            sharesError = nil
            shares = .loaded(shares: list, info: info, ms: ms)
            return .listed(info)
        case .failure(let error):
            sharesError = error
            shares = .failed(Self.explain(error))
            return .failed(error)
        }
    }

    /// What went wrong, as the connect row says it, with the call that failed.
    static func explain(_ error: SMBError) -> String {
        if error.isNotTheSameServer {
            return "This isn’t the same server as before: another one answers at its address. PhotoX won’t use it."
        }
        if error.operation == "list shares", !error.disconnected {
            return "The server didn’t list its shared folders"
                + (error.message.isEmpty ? "." : " (\(error.message)).") + " Type the share name below."
        }
        let text = SMBSupport.explain(error)
        return text == error.description ? text : "\(text) (\(error.description))"
    }

    /// The share's pool (after `close()`, a new one that isn't kept: a
    /// view still going away gets it, its listing already stopped).
    func pool(for share: String) -> SMBPool {
        let key = share.lowercased()
        if let pool = pools[key] { return pool }
        var server = base
        server.share = share
        let pool = SMBPool(server: server, password: password, size: Self.poolSize, expectedServerGuid: expectedServerGuid)
        if !closed { pools[key] = pool }
        return pool
    }

    func listing(for place: SMBPlace) -> SMBFolderListing {
        if let listing = listings[place] { return listing }
        let listing = SMBFolderListing(place: place)
        if closed { listing.stop() } else { listings[place] = listing }
        return listing
    }

    /// Back from the background: iOS may have taken the sockets.
    func invalidate() {
        pools.values.forEach { $0.invalidate() }
    }

    /// Stops every listing (no new counts start), then disconnects every
    /// share's pool (off the main thread: a call may be in progress). The
    /// listings stay as they are, for a sheet still going away. A count
    /// already under way may connect once more; that connection goes when
    /// the pool does.
    func close() {
        closed = true
        listings.values.forEach { $0.stop() }
        let old = Array(pools.values)
        pools = [:]
        if !old.isEmpty { Task.detached { old.forEach { $0.disconnect() } } }
    }
}

/// One folder's listing: its subfolders (each counted, a few at a time, as
/// the counts arrive) and what it holds itself.
@MainActor @Observable
final class SMBFolderListing {
    let place: SMBPlace

    enum State: Equatable { case loading, loaded, failed(String) }
    private(set) var state: State = .loading

    struct Folder: Identifiable, Equatable {
        var name: String
        var openable: Bool
        /// Nil until counted.
        var summary: SMBFolderSummary?
        /// Couldn't be listed (e.g. access denied).
        var failed = false
        var id: String { name }
    }
    private(set) var folders: [Folder] = []
    /// What this folder holds itself.
    private(set) var here = SMBFolderSummary()
    /// A camera card, or a copy of one (`CardLayout`): it opens as one shoot
    /// though its photos are further down.
    var isCard: Bool {
        let there = folders.filter(\.openable).map(\.name)
        return CardLayout.isDCIM(place.name) ? there.contains(where: CardLayout.isCameraFolder) : there.contains(where: CardLayout.isDCIM)
    }
    /// What the share's connection agreed to (its encryption).
    private(set) var info: SMBSessionInfo?
    private(set) var entries = 0
    private(set) var listMs = 0.0
    /// All subfolders counted, in this long (nil: not yet).
    private(set) var countMs: Double?
    /// The browser closed: nothing more is listed or counted.
    @ObservationIgnored private(set) var stopped = false
    /// Why the listing failed (nil after one that worked).
    @ObservationIgnored private(set) var lastError: SMBError?


    /// Subfolders counted at once (the pool's other connections).
    nonisolated static let countsAtOnce = SMBBrowser.poolSize - 1

    init(place: SMBPlace) {
        self.place = place
    }

    func stop() { stopped = true }

    /// Lists the folder (once; again after a failure), then counts the
    /// subfolders not counted yet, again those that failed before (coming
    /// back to a folder retries them). Cancelled with the task (leaving the
    /// folder): counting stops after the listings in flight.
    /// `retryFailed`: false leaves a failed listing as it is (a refused
    /// password is never tried again by itself). `relist`: lists a loaded
    /// folder again (what's shown stays until the new listing; counts
    /// already made are kept).
    @discardableResult
    func load(_ pool: SMBPool, retryFailed: Bool = true, relist: Bool = false) async -> SMBBrowser.LoadOutcome {
        guard !stopped else { return .unchanged }
        if case .failed = state, !retryFailed { return .unchanged }
        var outcomeNow = SMBBrowser.LoadOutcome.unchanged
        if state != .loaded || relist {
            if state != .loaded { state = .loading }
            let path = place.path
            let outcome = await BlockingIO.run { () -> Result<([SMBEntry], SMBSessionInfo, Double), SMBError> in
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    let (entries, info) = try pool.use { connection in
                        let info = try connection.connect()
                        return (try connection.list(path), info)
                    }
                    return .success((entries, info, (ProcessInfo.processInfo.systemUptime - start) * 1000))
                } catch {
                    return .failure(SMBSupport.smb(error))
                }
            }
            guard !stopped else { return .unchanged }
            switch outcome {
            case .success(let (list, info, ms)):
                self.info = info
                lastError = nil
                outcomeNow = .listed(info)
                entries = list.count
                listMs = ms
                here = SMBFolderSummary.of(list)
                let counted = Dictionary(folders.map { ($0.name, $0.summary) }, uniquingKeysWith: { a, _ in a })
                folders = list.filter { $0.isDirectory && SMBBrowser.listed($0.name) }
                    .map { Folder(name: $0.name, openable: SMBBrowser.openable($0.name), summary: counted[$0.name] ?? nil) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                state = .loaded
            case .failure(let error):
                // A listing again that fails keeps what's shown.
                if relist, state == .loaded { return .failed(error) }
                lastError = error
                state = .failed(SMBBrowser.explain(error))
                return .failed(error)
            }
        }
        for i in folders.indices where folders[i].failed { folders[i].failed = false }
        await countFolders(pool)
        return outcomeNow
    }

    /// A folder of this name is listed here (any case).
    func lists(_ name: String) -> Bool {
        folders.contains { $0.name.lowercased() == name.lowercased() }
    }

    /// New Folder: makes one empty folder named `name` here, never replacing
    /// anything (a name already listed is refused first, and the server
    /// refuses one that's there), then lists it with the others, empty.
    /// When the outcome isn't clear (the server says it's there, or the
    /// connection went), the folder is listed again.
    func makeFolder(named name: String, _ pool: SMBPool) async -> Result<SMBPlace, SMBError> {
        let child = place.child(name)
        if lists(name) { return .failure(SMBError(operation: "mkdir", name: name, code: EEXIST)) }
        let path = child.path
        let outcome = await BlockingIO.run { () -> Result<Void, SMBError> in
            do {
                try pool.use { try $0.makeFolder(path) }
                return .success(())
            } catch {
                return .failure(SMBSupport.smb(error))
            }
        }
        if case .failure(let error) = outcome {
            if error.code == EEXIST || error.status == SMBStatus.objectNameCollision || error.disconnected {
                await load(pool, relist: true)
            }
            return .failure(error)
        }
        if !lists(name) {
            folders.append(Folder(name: name, openable: true, summary: SMBFolderSummary()))
            folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            here.folders += 1
            entries += 1
        }
        return .success(child)
    }

    /// A folder was made inside the listed folder `name`: its count goes up.
    func folderGained(_ name: String) {
        guard let i = folders.firstIndex(where: { $0.name == name }), var summary = folders[i].summary else { return }
        summary.folders += 1
        folders[i].summary = summary
    }

    private func countFolders(_ pool: SMBPool) async {
        let pending = folders.filter { $0.openable && $0.summary == nil }.map(\.name)
        guard !pending.isEmpty, !Task.isCancelled, !stopped else { return }
        let place = place
        let start = ProcessInfo.processInfo.systemUptime
        // The other connections made one at a time first (a no-op for
        // those already connected; again after the app was in the
        // background): some servers refuse several connects at once.
        await BlockingIO.run { pool.connectAll() }
        guard !Task.isCancelled, !stopped else { return }
        await withTaskGroup(of: (String, SMBFolderSummary?).self) { group in
            func add(_ name: String) {
                let path = place.child(name).path
                group.addTask {
                    let summary = await BlockingIO.run { () -> SMBFolderSummary? in
                        (try? pool.use { try $0.list(path) }).map(SMBFolderSummary.of)
                    }
                    return (name, summary)
                }
            }
            var next = 0
            while next < min(Self.countsAtOnce, pending.count) {
                add(pending[next])
                next += 1
            }
            for await (name, summary) in group {
                if let i = folders.firstIndex(where: { $0.name == name }) {
                    if let summary { folders[i].summary = summary } else { folders[i].failed = true }
                }
                if Task.isCancelled || stopped { continue }
                if next < pending.count {
                    add(pending[next])
                    next += 1
                }
            }
        }
        if !Task.isCancelled, !stopped, !folders.contains(where: { $0.openable && $0.summary == nil && !$0.failed }) {
            countMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
        }
    }
}
