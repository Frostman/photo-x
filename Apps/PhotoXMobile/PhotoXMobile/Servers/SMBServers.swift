import Foundation
import PhotoXFiles
import PhotoXSMB
import Synchronization

/// The connections to saved servers, for every window, made on first use
/// with the server's own settings and password: per share, a pool for
/// reads (indexing, photos), one connection of its own for writes, so a
/// rating never waits behind photo reads, and two for playing videos, which
/// hold up neither. Every connection refuses another
/// server at the saved address (the pinned server ID, SR11).
///
/// Two guards keep a server from being hammered: after a refused sign-in,
/// or with no password to sign in with, nothing is sent to that server
/// until the user signs in (no account lockout); after a connection
/// couldn't be made, calls fail at once for a short while (one unreachable
/// server doesn't hold up every save).
///
/// Thread-safe: the file systems call it from any thread. The saved list
/// lives in `ServerStore` (main actor), which hands each change to `update`.
final class SMBServers: @unchecked Sendable {
    let passwords: ServerPasswords
    /// What a connection found, for the saved list (called on any thread).
    var onConnection: (@Sendable (UUID, ConnectionReport) -> Void)?
    /// How long calls fail at once after a server couldn't be reached.
    let unreachablePause: TimeInterval
    private let now: @Sendable () -> TimeInterval

    private struct State {
        var servers: [UUID: SavedServer] = [:]
        var shares: [ShareKey: Share] = [:]
        /// Servers whose sign-in was refused, or that have no password:
        /// nothing is sent until the user signs in.
        var signInNeeded: Set<UUID> = []
        /// Servers that couldn't be reached, and until when calls fail at once.
        var unreachableUntil: [UUID: TimeInterval] = [:]
        /// Servers where another machine answered (its ID differs from the
        /// pinned one): nothing is sent until the user edits the server or
        /// signs in again.
        var notTheSame: Set<UUID> = []
        /// Bumped whenever a server's connections are closed, so a share
        /// made from older settings is never kept.
        var generation: [UUID: Int] = [:]
    }

    private struct ShareKey: Hashable {
        var server: UUID
        var share: String
    }

    /// A share's connections: reads (with their size cache), writes, and
    /// the ones videos play over (connected only once one does).
    final class Share: @unchecked Sendable {
        let reads: SMBPool
        let writes: SMBPool
        let streams: SMBPool
        let fileSystem: SMBFileSystem
        private let closedFlag = Mutex(false)
        /// Closed (settings changed, Remove Server): calls through `SMBServers.call`
        /// refuse it.
        var isClosed: Bool { closedFlag.withLock { $0 } }
        init(server: SMBServer, password: String, saved: SavedServer) {
            reads = SMBPool(server: server, password: password, size: saved.poolSize, expectedServerGuid: saved.serverID)
            writes = SMBPool(server: server, password: password, size: 1, expectedServerGuid: saved.serverID)
            streams = SMBPool(server: server, password: password, size: 2, expectedServerGuid: saved.serverID)
            fileSystem = SMBFileSystem(pool: reads, plan: saved.plan)
        }

        private let reported = Mutex(false)
        /// True once: the first caller reports the connection.
        func claimReport() -> Bool { reported.withLock { was in defer { was = true }; return !was } }

        /// Marks it closed at once (its connections go later).
        func closedFlagOnly() { closedFlag.withLock { $0 = true } }

        func disconnect() {
            closedFlag.withLock { $0 = true }
            reads.disconnect()
            writes.disconnect()
            streams.disconnect()
        }

        func invalidate() {
            reads.invalidate()
            writes.invalidate()
            streams.invalidate()
        }
    }

    private let state = Mutex(State())

    init(passwords: ServerPasswords = ServerPasswords(), unreachablePause: TimeInterval = 10,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.passwords = passwords
        self.unreachablePause = unreachablePause
        self.now = now
    }

    /// The saved servers as they are now. A server whose sign-in, address,
    /// speed or pinned ID changed, or that's gone, has its connections closed.
    /// An ID pinned for the first time is a change too: the connections
    /// made before it are remade pinned.
    func update(_ servers: [SavedServer]) {
        let closed: [Share] = state.withLock { s in
            let byID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var closed: [Share] = []
            for (key, share) in s.shares {
                guard let now = byID[key.server], let was = s.servers[key.server], now.sameSignIn(as: was),
                      now.plan == was.plan, now.poolSize == was.poolSize, now.serverID == was.serverID else {
                    share.closedFlagOnly()
                    closed.append(share)
                    s.shares[key] = nil
                    continue
                }
            }
            for id in s.servers.keys {
                guard let now = byID[id], let was = s.servers[id] else { s.generation[id, default: 0] += 1; continue }
                if !now.sameSignIn(as: was) || now.serverID != was.serverID {
                    s.signInNeeded.remove(id)
                    s.unreachableUntil[id] = nil
                    s.notTheSame.remove(id)
                }
                if !now.sameSignIn(as: was) || now.plan != was.plan || now.poolSize != was.poolSize || now.serverID != was.serverID {
                    s.generation[id, default: 0] += 1
                }
            }
            s.servers = byID
            return closed
        }
        Self.disconnectLater(closed)
    }

    /// Disconnecting waits for a call in progress: never on the caller's
    /// (often the main) thread.
    private static func disconnectLater(_ shares: [Share]) {
        guard !shares.isEmpty else { return }
        for share in shares { share.closedFlagOnly() }
        DispatchQueue.global(qos: .utility).async { for share in shares { share.disconnect() } }
    }

    func server(_ id: UUID) -> SavedServer? { state.withLock { $0.servers[id] } }

    /// A new password was saved for `id` (Sign In): its connections are
    /// made again with it, and calls go to the server again.
    func signedIn(_ id: UUID) {
        close(id)
        state.withLock { s in
            s.signInNeeded.remove(id)
            s.unreachableUntil[id] = nil
            s.notTheSame.remove(id)
        }
    }

    /// Seconds left of `id`'s pause as unreachable (nil: not paused).
    func pauseLeft(_ id: UUID) -> TimeInterval? {
        state.withLock { s in s.unreachableUntil[id].map { $0 - now() }.flatMap { $0 > 0 ? $0 : nil } }
    }

    /// Try Again on a server that wasn't the same: looked at afresh.
    func lookAgain(_ id: UUID) {
        state.withLock { s in
            s.notTheSame.remove(id)
            s.unreachableUntil[id] = nil
        }
    }

    /// Another server answered at `id`'s address (latched until Edit,
    /// Sign In, Try Again or the app's return from the background).
    func isNotTheSame(_ id: UUID) -> Bool { state.withLock { $0.notTheSame.contains(id) } }

    /// The server waits for the user to sign in.
    func needsSignIn(_ id: UUID) -> Bool { state.withLock { $0.signInNeeded.contains(id) } }

    /// Closes every connection of `id` (Remove Server, Edit), or of every server.
    func close(_ id: UUID? = nil) {
        let closed: [Share] = state.withLock { s in
            let keys = s.shares.keys.filter { id == nil || $0.server == id }
            for key in keys { s.generation[key.server, default: 0] += 1 }
            if let id { s.generation[id, default: 0] += 1 }
            return keys.compactMap { s.shares.removeValue(forKey: $0) }
        }
        Self.disconnectLater(closed)
    }

    /// Back from the background: every connection is made again at its
    /// next call (iOS closes the sockets of a suspended app), and an
    /// unreachable server is tried again.
    func invalidateAll() {
        let shares = state.withLock { s in
            s.unreachableUntil = [:]
            // Maybe back on the network where the saved server is: looked at
            // again (another server still there is refused again).
            s.notTheSame = []
            return Array(s.shares.values)
        }
        for share in shares { share.invalidate() }
    }

    /// The share's connections, made on first use. Throws, without
    /// touching the network: `ENEEDAUTH` when the server waits for a sign-in
    /// (refused before, or no password: Remember Password off, after a
    /// relaunch), `EHOSTDOWN` while it's paused as unreachable, `ENODEV`
    /// for a server that isn't saved any more.
    func share(_ location: SMBLocation, _ operation: FileSystemError.Operation) throws(FileSystemError) -> Share {
        let key = ShareKey(server: location.server, share: location.share.lowercased())
        let found: (Share?, SavedServer?, Int32?, Int) = state.withLock { s in
            let generation = s.generation[location.server, default: 0]
            if s.notTheSame.contains(location.server) { return (nil, nil, ENODEV, generation) }
            if s.signInNeeded.contains(location.server) { return (nil, nil, ENEEDAUTH, generation) }
            if let until = s.unreachableUntil[location.server], until > now() { return (nil, nil, EHOSTDOWN, generation) }
            return (s.shares[key], s.servers[location.server], nil, generation)
        }
        if let code = found.2 { throw FileSystemError(operation, name: location.name, code: code) }
        if let share = found.0 { return share }
        guard let server = found.1 else { throw FileSystemError(operation, name: location.name, code: ENODEV) }
        let password: String?
        do {
            password = try passwords.password(for: server)
        } catch {
            throw FileSystemError(operation, name: location.name, code: EIO)
        }
        guard let password else {
            state.withLock { _ = $0.signInNeeded.insert(location.server) }
            onConnection?(location.server, ConnectionReport(signInNeeded: true))
            throw FileSystemError(operation, name: location.name, code: ENEEDAUTH)
        }
        let made = Share(server: server.server(share: location.share), password: password, saved: server)
        let id = location.server
        made.fileSystem.onError = { [weak self, weak made] error in
            guard let self, let made, !made.isClosed else { return }
            self.note(id, code: error.code, error: error)
        }
        let kept: Share? = state.withLock { s in
            // Settings changed meanwhile: made from the old ones, so not kept.
            guard s.generation[location.server, default: 0] == found.3 else { return nil }
            if let existing = s.shares[key] { return existing }
            s.shares[key] = made
            return made
        }
        guard let kept else {
            made.closedFlagOnly()
            throw FileSystemError(operation, name: location.name, code: EAGAIN)
        }
        return kept
    }

    /// Runs `body`, noting what a failure says about the server: a refused
    /// sign-in stops calls to it until the user signs in; a connection that
    /// couldn't be made pauses it; another server at its address is reported.
    func call<T>(_ location: SMBLocation, _ operation: FileSystemError.Operation,
                 _ body: (Share) throws -> T) throws -> T {
        let share = try share(location, operation)
        guard !share.isClosed else { throw FileSystemError(operation, name: location.name, code: EAGAIN) }
        do {
            let result = try body(share)
            reportOnce(location.server, share)
            return result
        } catch {
            // A late failure on connections already closed (new password,
            // new settings) says nothing about the server now.
            if !share.isClosed, let code = (error as? FileSystemError)?.code ?? (error as? SMBError)?.code {
                note(location.server, code: code, error: error as? SMBError)
            }
            throw error
        }
    }

    /// The first call that worked on a share tells the saved list what the
    /// connection agreed to (encrypted or not).
    private func reportOnce(_ id: UUID, _ share: Share) {
        guard !share.isClosed, share.claimReport(),
              let info = (share.reads.connections + share.writes.connections + share.streams.connections).lazy.compactMap(\.info).first else { return }
        onConnection?(id, ConnectionReport(info: info))
    }

    /// What a failed call says about its server: a refused sign-in stops
    /// calls until the user signs in; another server at the address stops
    /// them until the server is edited; a connection that couldn't be made
    /// (only that: a request lost on a working connection is retried as
    /// usual) pauses the server briefly.
    func note(_ id: UUID, code: Int32, error: SMBError? = nil) {
        if code == EAUTH {
            state.withLock { _ = $0.signInNeeded.insert(id) }
            onConnection?(id, ConnectionReport(error: error ?? SMBError(operation: "connect", name: "", code: EAUTH)))
        } else if let error, error.isNotTheSameServer {
            state.withLock { _ = $0.notTheSame.insert(id) }
            onConnection?(id, ConnectionReport(error: error))
        } else if let error, error.operation == "connect", error.disconnected {
            let until = now() + unreachablePause
            state.withLock { $0.unreachableUntil[id] = until }
            onConnection?(id, ConnectionReport(error: error, paused: unreachablePause))
        }
    }

    /// A connection of its own for one export into `location`'s share,
    /// pinned like every other; refused at once while the server waits for
    /// a sign-in, is paused, or isn't the same server.
    func exportConnections(_ location: SMBLocation) throws(FileSystemError) -> (file: SMBConnection, pieces: SMBPool, plan: SMBReadPlan) {
        _ = try share(location, .target)
        guard let server = server(location.server) else { throw FileSystemError(.target, name: location.name, code: ENODEV) }
        let password: String?
        do { password = try passwords.password(for: server) } catch {
            throw FileSystemError(.target, name: location.name, code: EIO)
        }
        guard let password else { throw FileSystemError(.target, name: location.name, code: ENEEDAUTH) }
        let share = server.server(share: location.share)
        // Connected only once a file is big enough to need them.
        return (SMBConnection(server: share, password: password, expectedServerGuid: server.serverID),
                SMBPool(server: share, password: password, size: server.plan.pieces, expectedServerGuid: server.serverID), server.plan)
    }

    // MARK: Identity (SR11)

    /// The identity the journal keeps for a server's share: the saved
    /// server's own ID and the share, so it stays the same whatever the
    /// server sends; that it's still the same server is checked on every
    /// connection (its pinned ID). Never shown or logged.
    static func identity(_ location: SMBLocation) -> VolumeIdentity {
        VolumeIdentity(kind: .shareSource,
                       value: "photox-smb://\(location.server.uuidString.lowercased())/\(location.share.lowercased())")
    }

    /// The share's identity once a connection to it works (connecting if
    /// needed on the write connection), or nil when another server answers
    /// at the saved address (nothing is read from or written to it). A
    /// connection that can't be made throws (`operation`, its errno): a
    /// passing failure, retried; never "another volume".
    func liveIdentity(_ location: SMBLocation, _ operation: FileSystemError.Operation) throws(FileSystemError) -> VolumeIdentity? {
        if isNotTheSame(location.server) { return nil }
        let share = try share(location, operation)
        guard !share.isClosed else { throw FileSystemError(operation, name: location.name, code: EAGAIN) }
        do {
            let info = try share.writes.use { try $0.connect() }
            // Connections closed meanwhile (new details) say nothing now.
            if !share.isClosed { onConnection?(location.server, ConnectionReport(info: info)) }
            return Self.identity(location)
        } catch {
            let smb = SMBSupport.smb(error)
            if !share.isClosed { note(location.server, code: smb.code, error: smb) }
            if smb.isNotTheSameServer { return nil }
            throw FileSystemError(operation, name: location.name, code: smb.code)
        }
    }
}

/// What one connection to a saved server found.
struct ConnectionReport: Sendable {
    var info: SMBSessionInfo?
    var error: SMBError?
    /// No password to sign in with (Remember Password off, after a relaunch).
    var signInNeeded = false
    /// Calls to the server fail at once for this long (it couldn't be reached).
    var paused: TimeInterval?
}
