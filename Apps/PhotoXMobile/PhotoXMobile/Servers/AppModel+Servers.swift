import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXSMB
import PhotoXSidecar

extension AppModel {
    /// What a connection to saved server `id` found, for its row (SR12:
    /// the last result, never probed). Saved only when something changed,
    /// or the date is a minute old: every save's connection reports.
    func serverConnected(_ id: UUID, _ report: ConnectionReport) {
        if report.signInNeeded || report.error?.code == EAUTH {
            passwordNeeded.insert(id)
        } else if report.info != nil {
            passwordNeeded.remove(id)
        }
        // Back (any connection to it worked): the ratings that waited for it
        // are tried now, not at its next look.
        if report.info != nil { reconnector.answered(.server(id)) }
        serverStore.update(id) { server in
            let before = server.last
            var last = before ?? LastConnection(date: .now, outcome: .unreachable)
            if let info = report.info {
                last.outcome = .connected
                last.dialect = info.dialect
                last.encrypted = info.encrypted
                // Pinned at the first connection that gave an ID (a server
                // saved before PhotoX pinned them has none yet).
                if server.serverID == nil { server.serverID = info.serverGuid }
            } else if let error = report.error, error.code != ENEEDAUTH {
                last.outcome = error.isNotTheSameServer ? .notTheSameServer : error.code == EAUTH ? .signInRefused : .unreachable
            } else {
                return
            }
            last.date = before.map { $0.outcome == last.outcome && $0.dialect == last.dialect && $0.encrypted == last.encrypted
                && Date.now.timeIntervalSince($0.date) < 60 ? $0.date : .now } ?? .now
            server.last = last
        }
    }
}

extension AppModel {
    /// Where a folder is, for its chip and indexing screen: a saved
    /// server's folder is a network share named by its share; anything
    /// else is read from its volume.
    func location(of folder: URL) -> FolderLocation {
        guard let place = SMBLocation(folder) else { return FolderLocation.of(folder) }
        return FolderLocation(kind: .networkShare, volumeName: place.share)
    }

    /// Photos indexing reads at a time: the server's own setting (SR16)
    /// for its folders, the indexer's default elsewhere.
    func indexInFlight(for folder: URL) -> Int {
        guard let place = SMBLocation(folder), let server = serverStore.server(place.server) else { return Indexer.defaultInFlight }
        return max(1, server.indexInFlight)
    }

    /// How much of a photo Export reads at a time from `folder`: enough for
    /// all of the server's pieces to travel at once.
    func exportChunk(for folder: URL) -> Int {
        let usual = 4 << 20
        guard let place = SMBLocation(folder), let plan = serverStore.server(place.server)?.plan else { return usual }
        return max(usual, plan.pieces * plan.pieceSize)
    }

    /// The sidecar's storage stopped answering and is being reconnected by
    /// itself (`Reconnector`; until everything on it is saved).
    func reconnecting(_ location: SidecarLocation?) -> Bool {
        guard let location else { return false }
        return reconnector.reconnecting(StorageKey(location))
    }

    /// The sidecar's storage stopped answering less than 30 s ago: shown
    /// as saving, not yet as waiting.
    func inQuietWindow(_ location: SidecarLocation?) -> Bool {
        guard let location else { return false }
        return reconnector.isQuiet(StorageKey(location))
    }

    /// Looks at a saved server that stopped answering: once its pause is
    /// over, one call on a read connection (never the write connection,
    /// whose calls run on the sidecar queue's one I/O thread, where a
    /// card's ratings would wait behind it): the folder's details, or for
    /// a share's top level, its list. A server that answers but refuses
    /// the sign-in, or no longer has the folder, needs the user.
    nonisolated static func probeServer(_ servers: SMBServers, folder: URL) async -> ProbeResult {
        guard let location = SMBLocation(folder) else { return .missing }
        while let left = servers.pauseLeft(location.server) {
            guard !Task.isCancelled else { return .missing }
            try? await Task.sleep(for: .seconds(left + 0.25))
        }
        let id = location.server
        if servers.isNotTheSame(id) || servers.needsSignIn(id) { return .needsUser }
        return await BlockingIO.run {
            do {
                try servers.call(location, .open) { share in
                    if location.path.isEmpty {
                        _ = try share.fileSystem.names(in: SMBFileSystem.url(""))
                    } else {
                        _ = try share.reads.use { try $0.stat(location.path) }
                    }
                }
                return .back
            } catch {
                if servers.isNotTheSame(id) || servers.needsSignIn(id) { return .needsUser }
                let smb = SMBSupport.smb(error)
                let gone = (smb.status == SMBStatus.objectNameNotFound || smb.status == SMBStatus.objectPathNotFound)
                    && !smb.disconnected
                return gone || smb.code == ENOENT || smb.code == ENOTDIR ? .needsUser : .missing
            }
        }
    }

    /// The saved server a folder is on, if it's on one.
    func savedServer(of folder: URL) -> SavedServer? {
        SMBLocation(folder).flatMap { serverStore.server($0.server) }
    }
}

extension AppModel {
    /// The app came back from the background: connections to servers are
    /// stale (iOS closes a suspended app's sockets), so they're made again,
    /// ratings waiting for a server folder are tried again, and storage
    /// that stopped answering is looked at again now.
    func serversBackInForeground() {
        servers.invalidateAll()
        if unsettled.keys.contains(where: { SMBLocation.isServerURL($0.folder) }) {
            Task { await queue.retryWaiting() }
        }
        reconnector.tryAll()
    }
}

/// What Add Server and Edit Server hold while being filled in.
struct ServerDraft: Equatable {
    var name = ""
    var host = ""
    var port = "445"
    var user = ""
    var domain = ""
    var password = ""
    var remembersPassword = true
    var plan = SavedServer.defaultPlan
    var indexInFlight = SavedServer.defaultIndexInFlight

    init() {}

    init(_ server: SavedServer) {
        name = server.name
        host = server.host
        port = String(server.port)
        user = server.user
        domain = server.domain
        remembersPassword = server.remembersPassword
        plan = server.plan
        indexInFlight = server.indexInFlight
    }

    var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }
    var portNumber: Int? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1 ... 65535).contains($0) ? $0 : nil } }

    /// Address, user and a valid port are there (the password is checked
    /// by Connect).
    var isComplete: Bool {
        !trimmedHost.isEmpty && !trimmedHost.contains("/") && !user.trimmingCharacters(in: .whitespaces).isEmpty && portNumber != nil
    }

    /// The draft as a saved server with `id`.
    func server(id: UUID) -> SavedServer {
        SavedServer(id: id, name: name.trimmingCharacters(in: .whitespaces), host: trimmedHost, port: portNumber ?? 445,
                    user: user.trimmingCharacters(in: .whitespaces), domain: domain.trimmingCharacters(in: .whitespaces),
                    plan: plan, indexInFlight: indexInFlight, remembersPassword: remembersPassword)
    }
}

extension AppModel {
    /// Signs in to `server` with `password` (its IPC$ share: no share is
    /// needed), on a connection of its own. What it agreed to, or why not,
    /// in words.
    nonisolated static func testSignIn(_ server: SavedServer, password: String) async -> Result<SMBSessionInfo, SMBError> {
        await BlockingIO.run {
            let connection = SMBConnection(server: server.server(share: "IPC$"), password: password, timeout: 10,
                                           expectedServerGuid: server.serverID)
            defer { connection.disconnect() }
            do throws(SMBError) {
                return .success(try connection.connect())
            } catch {
                return .failure(error)
            }
        }
    }

    /// What a failed sign-in says to the user.
    static func explain(_ error: SMBError, server: SavedServer) -> String {
        if error.isNotTheSameServer {
            return "This isn’t the same server as before: another one answers at \(server.address). PhotoX won’t save ratings to it."
        }
        if error.code == EAUTH || error.status == SMBStatus.logonFailure {
            // A locked, disabled or expired account says so.
            if error.status != 0, error.status != SMBStatus.logonFailure, let reason = SMBStatus.name(error.status) {
                return "\(server.title) refused the sign-in: \(reason)."
            }
            return "\(server.title) didn’t accept the user name or password."
        }
        // Before "can't reach": libsmb2's own encryption refusals carry no
        // server status, so they look like a lost connection.
        let message = error.message.lowercased()
        if message.contains("encryption") || message.contains("cipher") {
            return "\(server.title) requires an encryption method PhotoX doesn’t have. PhotoX uses AES-128-CCM: on the server, allow it, or set encryption to automatic."
        }
        if error.disconnected {
            let resolved = error.resolved.map { " (it resolves to \($0))" } ?? ""
            return "Can’t reach \(server.address)\(resolved). Check that it’s on and on the same network, and that Local Network is on for PhotoX in Settings → Apps → PhotoX."
        }
        switch error.status {
        case SMBStatus.accessDenied:
            return "\(server.title) refused access. The user may not have access here, or the server allows only AES-GCM encryption (PhotoX has AES-128-CCM)."
        case SMBStatus.badNetworkName: return "\(server.title) has no share by that name."
        case SMBStatus.objectNameNotFound, SMBStatus.objectPathNotFound: return "That folder isn’t on \(server.title) any more."
        default: return "\(server.title) didn’t answer as expected. Try again."
        }
    }

    /// What a sign-in found decides the row's lock only when it's sure: the
    /// whole session encrypted means every share is; an unencrypted one says
    /// nothing about a share that encrypts on its own (the shares' own
    /// connections tell then).
    static func encrypted(_ info: SMBSessionInfo, before: Bool?) -> Bool? {
        info.encrypted ? true : before
    }

    /// Add Server: connects first (Connect is the test), and only a sign-in
    /// that worked is saved (a typo never reaches the Keychain). Returns
    /// the saved server, or why not.
    func addServer(_ draft: ServerDraft) async -> Result<SavedServer, ServerFailure> {
        var server = draft.server(id: UUID())
        switch await Self.testSignIn(server, password: draft.password) {
        case .failure(let error):
            return .failure(ServerFailure(message: Self.explain(error, server: server)))
        case .success(let info):
            // Back was tapped meanwhile: nothing is saved.
            guard !Task.isCancelled else { return .failure(ServerFailure(message: "Cancelled.")) }
            server.serverID = info.serverGuid
            server.last = LastConnection(date: .now, outcome: .connected, dialect: info.dialect,
                                         encrypted: Self.encrypted(info, before: nil))
            do {
                try servers.passwords.signedIn(server, password: draft.password)
            } catch {
                return .failure(ServerFailure(message: "The password couldn’t be saved (\(error))."))
            }
            serverStore.save(server)
            servers.signedIn(server.id)
            passwordNeeded.remove(server.id)
            return .success(server)
        }
    }

    /// Edit Server. A new address, port, user, domain or password connects
    /// first and is saved only if that works; a new name or speed saves at
    /// once. Remember Password moves the password in or out of the Keychain.
    func editServer(_ id: UUID, _ draft: ServerDraft) async -> ServerFailure? {
        guard let old = serverStore.server(id) else { return ServerFailure(message: "This server isn’t saved any more.") }
        var server = draft.server(id: id)
        server.serverID = old.serverID
        server.last = old.last
        // The last speed test stays, unless it was another address.
        if server.host == old.host, server.port == old.port { server.speedTest = old.speedTest }
        let password: String?
        if !draft.password.isEmpty {
            password = draft.password
        } else if !server.sameSignIn(as: old) || server.remembersPassword != old.remembersPassword {
            do {
                password = try servers.passwords.password(for: old)
            } catch {
                return ServerFailure(message: "The saved password couldn’t be read. Type it again.")
            }
            if password == nil, !server.sameSignIn(as: old) {
                return ServerFailure(message: "Type the password to sign in with the new details.")
            }
        } else {
            password = nil
        }
        if let password, !server.sameSignIn(as: old) || !draft.password.isEmpty {
            switch await Self.testSignIn(server, password: password) {
            case .failure(let error): return ServerFailure(message: Self.explain(error, server: server))
            case .success(let info):
                guard !Task.isCancelled else { return ServerFailure(message: "Cancelled.") }
                server.last = LastConnection(date: .now, outcome: .connected, dialect: info.dialect,
                                             encrypted: Self.encrypted(info, before: old.last?.encrypted))
                // Pinned meanwhile (same server details): kept. Still none:
                // this connection's, the server at the details now saved.
                if server.sameSignIn(as: old) {
                    server.serverID = server.serverID ?? serverStore.server(id)?.serverID
                }
                if server.serverID == nil { server.serverID = info.serverGuid }
            }
        }
        // Removed in another window while this one waited: it stays removed.
        guard serverStore.server(id) != nil else { return ServerFailure(message: Self.removedMeanwhile) }
        if let password {
            do { try servers.passwords.signedIn(server, password: password) } catch {
                return ServerFailure(message: "The password couldn’t be saved (\(error)).")
            }
        }
        serverStore.save(server)
        if password != nil {
            servers.signedIn(id)
            passwordNeeded.remove(id)
            retryUnsaved()
        }
        return nil
    }

    /// Sign In for a server that needs its password (none this launch, or
    /// refused): connects, saves it as Remember Password says, and tries
    /// the ratings waiting for it again.
    func signIn(_ id: UUID, password: String, remember: Bool) async -> ServerFailure? {
        guard var server = serverStore.server(id) else { return ServerFailure(message: "This server isn’t saved any more.") }
        server.remembersPassword = remember
        switch await Self.testSignIn(server, password: password) {
        case .failure(let error):
            return ServerFailure(message: Self.explain(error, server: server))
        case .success(let info):
            guard !Task.isCancelled else { return ServerFailure(message: "Cancelled.") }
            server.last = LastConnection(date: .now, outcome: .connected, dialect: info.dialect,
                                         encrypted: Self.encrypted(info, before: server.last?.encrypted))
            // One pinned meanwhile is kept; else this connection's.
            // Removed in another window while this one waited: it stays removed.
            guard let now = serverStore.server(id) else { return ServerFailure(message: Self.removedMeanwhile) }
            if server.serverID == nil { server.serverID = now.serverID ?? info.serverGuid }
            do { try servers.passwords.signedIn(server, password: password) } catch {
                return ServerFailure(message: "The password couldn’t be saved (\(error)).")
            }
            serverStore.save(server)
            servers.signedIn(id)
            passwordNeeded.remove(id)
            retryUnsaved()
            return nil
        }
    }

    static let removedMeanwhile = "This server was removed in another window, so nothing was saved."

    /// Whether PhotoX has `id`'s password now (memory or Keychain).
    func hasPassword(_ id: UUID) -> Bool {
        guard let server = serverStore.server(id) else { return false }
        return (try? servers.passwords.password(for: server)) != nil
    }

    /// Folders on `id` with ratings not saved yet: this launch's and those
    /// the journal kept from earlier ones.
    func foldersWaiting(on id: UUID) async -> [URL] {
        var folders = Set(unsettled.keys.map(\.folder))
        for folder in await queue.journaledFolders { folders.insert(folder) }
        return folders.filter { SMBLocation($0)?.server == id }.sorted { $0.absoluteString < $1.absoluteString }
    }

    /// Why a server can't be removed now: shown as an alert.
    struct RemoveRefusal: Equatable {
        let title: String
        let message: String
        /// The other window to bring forward ("Show That Window"), if the
        /// server is in use there.
        var sceneID: String?
    }

    /// What Remove did.
    enum RemoveOutcome: Equatable {
        case removed
        /// Ratings wait that the user wasn't asked about: ask again.
        case askAgain([URL])
        /// Not removed, and why.
        case refused(RemoveRefusal)
    }

    /// Why Remove can't go ahead now, before asking (nil: it can).
    /// `window`: the window asking, so a shoot open there reads as "this
    /// window" and one open in any other window as "another window".
    func removeBlocked(_ id: UUID, from window: WindowModel?) -> RemoveRefusal? {
        guard let server = serverStore.server(id) else { return nil }
        let title = "Can’t Remove “\(server.title)”"
        let uses = folderUses { SMBLocation($0)?.server == id }
        // One use per window: its shoot if it has one (its Export's target
        // goes when the shoot closes), else its Export's target.
        var byWindow: [FolderUse] = []
        for use in uses {
            if let i = byWindow.firstIndex(where: { $0.window === use.window }) {
                if use.kind == .shoot, byWindow[i].kind != .shoot { byWindow[i] = use }
            } else {
                byWindow.append(use)
            }
        }
        // The asking window's own first, then the others, oldest first.
        let mine = byWindow.first { $0.window === window }
        let others = byWindow.filter { $0.window !== window }
        if let use = mine ?? others.first {
            let here = use.window === window
            let name = "“\(use.folder.lastPathComponent)”"
            let place = here ? "this window" : "another window"
            var message = switch use.kind {
            case .shoot:
                "\(name) from \(server.title) is open in \(place). Close it\(here ? "" : " there") first, then remove the server."
            case .exportTarget:
                "\(name) on \(server.title) is where Export in \(place) is saving. Close that Export first, then remove the server."
            }
            // Other windows using it too are counted.
            let rest = here ? others.count : others.count - 1
            if rest > 0 {
                message += here
                    ? " It’s also in use in \(rest == 1 ? "another window" : "\(rest) other windows")."
                    : " It’s also in use in \(rest == 1 ? "1 more window" : "\(rest) more windows")."
            }
            return RemoveRefusal(title: title, message: message, sceneID: others.first?.window.sceneID)
        }
        if speedTestsRunning.contains(id) {
            return RemoveRefusal(title: title, message: "A speed test is running on \(server.title). Let it finish first.")
        }
        if speedTestStore(id).load() != nil {
            return RemoveRefusal(title: title, message: "A speed test’s files are still on \(server.title). Remove them first (Test Speed…), or forget that test there.")
        }
        return nil
    }

    /// Remove Server, after the user confirmed. `confirmed`: the folders
    /// with waiting ratings the confirmation named, which the user chose to
    /// throw away; if any other folder has ratings waiting now, nothing is
    /// discarded and the user is asked again. Then the server, its password
    /// and its connections go. Nothing on the server changes.
    func removeServer(_ id: UUID, confirmed: Set<URL>, from window: WindowModel?) async -> RemoveOutcome {
        if let refusal = removeBlocked(id, from: window) { return .refused(refusal) }
        let title = "Can’t Remove “\(serverStore.server(id)?.title ?? "Server")”"
        let waiting = await foldersWaiting(on: id)
        guard Set(waiting).isSubset(of: confirmed) else { return .askAgain(waiting) }
        // Checked again just before anything is discarded (a window may have
        // opened a folder from it meanwhile).
        if let refusal = removeBlocked(id, from: window) { return .refused(refusal) }
        for folder in waiting {
            do {
                guard try await queue.discardFolder(folder) else {
                    return .refused(RemoveRefusal(title: title, message: "A rating is being saved to \(serverStore.server(id)?.title ?? "this server") right now. Try again in a moment."))
                }
            } catch {
                return .refused(RemoveRefusal(title: title, message: "The unsaved ratings couldn’t be cleared on this device. The server wasn’t removed."))
            }
        }
        // A shoot opened on it meanwhile keeps it.
        if let refusal = removeBlocked(id, from: window) { return .refused(refusal) }
        do {
            try servers.passwords.remove(id)
        } catch {
            return .refused(RemoveRefusal(title: title, message: "Its password couldn’t be removed from the Keychain. Try again."))
        }
        serverStore.remove(id)
        servers.close(id)
        passwordNeeded.remove(id)
        reconnector.forget(.server(id))
        speedTestStore(id).clear()
        speedTestStores[id] = nil
        return .removed
    }

    /// A saved server's browsing failed: what it says about the server
    /// (a refused password latches, so it isn't sent again by itself;
    /// another server at the address; unreachable) goes to its row.
    func browsingFailed(_ id: UUID, _ error: SMBError) {
        servers.note(id, code: error.code, error: error)
    }

    /// A saved server's shares were listed: a server saved without an ID
    /// (before PhotoX pinned them) gets the one it gave. Its row's lock
    /// stays the last share connection's (the list's own connection says
    /// nothing about a share's encryption).
    func browsingConnected(_ id: UUID, _ info: SMBSessionInfo) {
        guard let guid = info.serverGuid, serverStore.server(id)?.serverID == nil else { return }
        serverStore.update(id) { if $0.serverID == nil { $0.serverID = guid } }
    }

    /// The server can't be browsed now without the user: it waits for a
    /// sign-in (no password, or refused).
    func needsSignIn(_ id: UUID) -> Bool {
        passwordNeeded.contains(id) || servers.needsSignIn(id) || !hasPassword(id)
    }

    /// Try Again for a server that wasn't the same (back on its network):
    /// it's looked at afresh, and its waiting ratings tried again.
    func lookAgain(_ id: UUID) async {
        servers.lookAgain(id)
        guard let server = serverStore.server(id), let password = try? servers.passwords.password(for: server) else { return }
        switch await Self.testSignIn(server, password: password) {
        case .success(let info):
            serverConnected(id, ConnectionReport(info: info))
            retryUnsaved()
        case .failure(let error):
            servers.note(id, code: error.code, error: error)
            if !error.isNotTheSameServer, !error.disconnected { serverConnected(id, ConnectionReport(error: error)) }
        }
    }

    /// A browser for `id`'s shares and folders (nil: no password now).
    /// (Another server at the address isn't a reason here: the browser is
    /// pinned to the saved server's ID and refuses it itself, saying so.)
    func browser(for id: UUID) -> SMBBrowser? {
        guard !servers.needsSignIn(id),
              let server = serverStore.server(id), let password = try? servers.passwords.password(for: server) else { return nil }
        return SMBBrowser(base: server.server(share: ""), password: password, expectedServerGuid: server.serverID)
    }

    // MARK: Speed test (SR16, SV12)

    /// Where a server's speed-test record is kept (beside the saved
    /// servers; in memory when they are).
    func speedTestStore(_ id: UUID) -> SpeedTestRecordStore {
        if let known = speedTestStores[id] { return known }
        let url = serverStore.url?.deletingLastPathComponent()
            .appending(path: "speed-tests/\(id.uuidString.lowercased()).json")
        let store = SpeedTestRecordStore(url: url)
        speedTestStores[id] = store
        return store
    }

    /// A pool on `share` for the speed test, pinned like every other;
    /// refused while the server waits for a sign-in or isn't the same.
    func speedTestPool(_ id: UUID, share: String) -> Result<SMBPool, ServerFailure> {
        guard let server = serverStore.server(id) else { return .failure(ServerFailure(message: "The server isn’t saved any more.")) }
        if servers.needsSignIn(id) { return .failure(ServerFailure(message: "Sign in to \(server.title) first.")) }
        if servers.isNotTheSame(id) {
            return .failure(ServerFailure(message: "Another server answers at \(server.address). PhotoX won’t write to it."))
        }
        guard let password = try? servers.passwords.password(for: server) else {
            return .failure(ServerFailure(message: "Sign in to \(server.title) first."))
        }
        return .success(SMBPool(server: server.server(share: share), password: password, size: ServerSpeedTest.poolSize(),
                                expectedServerGuid: server.serverID))
    }

    /// A finished test is remembered at once (whatever the user picks).
    func speedTested(_ id: UUID, _ result: SpeedTestResult) {
        serverStore.update(id) { $0.speedTest = result }
    }

    /// Use the setting the test found fastest.
    func useSpeedPlan(_ id: UUID, _ plan: SMBReadPlan) {
        serverStore.update(id) { $0.plan = plan }
    }
}

struct ServerFailure: Error, Equatable {
    var message: String
}
