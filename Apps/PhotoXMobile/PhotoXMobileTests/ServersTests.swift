import Foundation
import PhotoXFiles
import PhotoXSMB
import Testing
@testable import PhotoXMobile

/// Servers: the saved list and passwords (no server needed).
@MainActor
struct ServersTests {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "photox-servers-\(UUID().uuidString)/servers.json")
    }

    @Test func savedServersComeBackInOrderWithoutPasswords() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = ServerStore(url: url)
        var a = SavedServer(name: "Home NAS", host: "nas.local", user: "editor")
        a.last = LastConnection(date: Date(timeIntervalSince1970: 1_800_000_000), outcome: .connected, dialect: "3.1.1", encrypted: true)
        let b = SavedServer(host: "192.168.1.20", port: 4450, user: "me", remembersPassword: false)
        store.save(a)
        store.save(b)
        store.move(from: [1], to: 0)
        let again = ServerStore(url: url)
        #expect(again.servers == [b, a])
        #expect(again.servers[1].title == "Home NAS" && again.servers[0].title == "192.168.1.20")
        #expect(again.servers[0].address == "192.168.1.20:4450")
        // Nothing secret in the file: no password field at all.
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("\"password\""))
        again.remove(a.id)
        #expect(ServerStore(url: url).servers == [b])
    }

    /// A list saved before servers stopped reopening at their last folder
    /// still reads; saving it again drops the old field.
    @Test func aServerSavedWithItsLastFolderStillReads() throws {
        let json = """
        {"id":"6F1C2A44-3B7E-4C55-9D2A-1E0F7B8C9D10","host":"nas.local","user":"editor","name":"Home NAS",
         "lastFolder":{"share":"Shoots","path":"2026/2026-12-20 Shoot"}}
        """
        let server = try JSONDecoder().decode(SavedServer.self, from: Data(json.utf8))
        #expect(server.title == "Home NAS" && server.host == "nas.local" && server.user == "editor")
        let again = try String(decoding: JSONEncoder().encode(server), as: UTF8.self)
        #expect(!again.contains("lastFolder"), "\(again)")
    }

    @Test func anUnreadableListIsLeftAlone() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = ServerStore(url: url)
        #expect(store.servers.isEmpty && store.unreadable != nil)
        store.save(SavedServer(host: "nas.local", user: "editor"))
        #expect(try Data(contentsOf: url) == Data("not json".utf8))
    }

    @Test func newServersUseTheMeasuredSpeedSettings() {
        let server = SavedServer(host: "nas.local", user: "editor")
        #expect(server.plan == SMBReadPlan(pieces: 16, pieceSize: 512 << 10))
        #expect(server.indexInFlight == 16 && server.remembersPassword && server.port == 445)
        #expect(server.poolSize == 16)
        #expect(SavedServer.plans.first == server.plan)
        #expect(server.server(share: "Shoots") == SMBServer(host: "nas.local", share: "Shoots", user: "editor"))
    }

    @Test func passwordsAreRememberedOnlyWhenAsked() throws {
        let keychain = MemoryPasswords()
        let passwords = ServerPasswords(keychain: keychain)
        var server = SavedServer(host: "nas.local", user: "editor")
        try passwords.signedIn(server, password: "one")
        #expect(try passwords.password(for: server) == "one")
        #expect(try keychain.password(for: server.id) == "one")
        // Remember off: the Keychain copy goes; memory keeps it this launch.
        server.remembersPassword = false
        try passwords.signedIn(server, password: "two")
        #expect(try keychain.password(for: server.id) == nil)
        #expect(try passwords.password(for: server) == "two")
        // A relaunch (fresh memory): asked again.
        #expect(try ServerPasswords(keychain: keychain).password(for: server) == nil)
        try passwords.remove(server.id)
        #expect(try passwords.password(for: server) == nil)
    }

    /// The real Keychain on the simulator: one item per server, by its ID.
    @Test func theKeychainKeepsOneItemPerServer() throws {
        let keychain = KeychainPasswords()
        let a = SavedServer(host: "nas.local", user: "editor"), b = SavedServer(host: "nas.local", user: "editor")
        defer {
            try? keychain.remove(for: a.id)
            try? keychain.remove(for: b.id)
        }
        try keychain.save("first", for: a.id, server: a)
        try keychain.save("second", for: b.id, server: b)
        try keychain.save("first again", for: a.id, server: a)
        #expect(try keychain.password(for: a.id) == "first again")
        #expect(try keychain.password(for: b.id) == "second")
        try keychain.remove(for: a.id)
        #expect(try keychain.password(for: a.id) == nil)
        #expect(try keychain.password(for: b.id) == "second")
        try keychain.remove(for: a.id)
    }
}

/// The saved servers' connections, without a server: nothing here connects.
struct SMBServersTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0.0
        var now: Double { lock.withLock { value } }
        func advance(_ seconds: Double) { lock.withLock { value += seconds } }
    }

    private func code(_ body: () throws -> Void) -> Int32? {
        do {
            try body()
            return nil
        } catch {
            return (error as? FileSystemError)?.code
        }
    }

    @Test func aMissingOrRefusedPasswordStopsCallsUntilSignIn() throws {
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        let servers = SMBServers(passwords: passwords)
        let server = SavedServer(host: "127.0.0.1", port: 9, user: "editor")
        servers.update([server])
        let place = SMBLocation(server: server.id, share: "Shoots")
        #expect(code { _ = try servers.share(place, .read) } == ENEEDAUTH)
        #expect(servers.needsSignIn(server.id))
        try passwords.signedIn(server, password: "secret")
        // Still waiting: only Sign In lets calls through again.
        #expect(code { _ = try servers.share(place, .read) } == ENEEDAUTH)
        servers.signedIn(server.id)
        #expect(code { _ = try servers.share(place, .read) } == nil)
        servers.note(server.id, code: EAUTH)
        #expect(code { _ = try servers.share(place, .read) } == ENEEDAUTH)
        servers.signedIn(server.id)
        #expect(code { _ = try servers.share(place, .read) } == nil)
    }

    @Test func aServerThatCantBeReachedIsPausedBriefly() throws {
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        let clock = Clock()
        let servers = SMBServers(passwords: passwords, unreachablePause: 10, now: { clock.now })
        let server = SavedServer(host: "127.0.0.1", port: 9, user: "editor")
        servers.update([server])
        try passwords.signedIn(server, password: "secret")
        let place = SMBLocation(server: server.id, share: "Shoots")
        // A request lost on a working connection: retried as usual, no pause.
        servers.note(server.id, code: ENOTCONN, error: SMBError(operation: "read", name: "", code: ENOTCONN, disconnected: true))
        #expect(code { _ = try servers.share(place, .read) } == nil)
        // A connection that couldn't be made: calls fail at once for a while.
        servers.note(server.id, code: ECONNREFUSED, error: SMBError(operation: "connect", name: "", code: ECONNREFUSED, disconnected: true))
        #expect(code { _ = try servers.share(place, .read) } == EHOSTDOWN)
        clock.advance(11)
        #expect(code { _ = try servers.share(place, .read) } == nil)
        // Back from the background: tried again at once.
        servers.note(server.id, code: ECONNREFUSED, error: SMBError(operation: "connect", name: "", code: ECONNREFUSED, disconnected: true))
        servers.invalidateAll()
        #expect(code { _ = try servers.share(place, .read) } == nil)
    }

    @Test func anotherServerAtTheAddressIsLatchedUntilEdited() throws {
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        let servers = SMBServers(passwords: passwords)
        var server = SavedServer(host: "127.0.0.1", port: 9, user: "editor")
        server.serverID = "00112233445566778899aabbccddeeff"
        servers.update([server])
        try passwords.signedIn(server, password: "secret")
        let place = SMBLocation(server: server.id, share: "Shoots")
        servers.note(server.id, code: ENODEV,
                     error: SMBError(operation: "connect", name: "", code: ENODEV, message: SMBConnection.notTheSameServer))
        #expect(servers.isNotTheSame(server.id))
        #expect(code { _ = try servers.share(place, .read) } == ENODEV)
        #expect((try? servers.liveIdentity(place, .open)) == .some(nil), "never written to")
        server.host = "127.0.0.2"
        servers.update([server])
        #expect(!servers.isNotTheSame(server.id))
    }

    @Test func changedSettingsCloseTheShareAndMakeANewOne() throws {
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        let servers = SMBServers(passwords: passwords)
        var server = SavedServer(host: "127.0.0.1", port: 9, user: "editor")
        servers.update([server])
        try passwords.signedIn(server, password: "secret")
        let place = SMBLocation(server: server.id, share: "Shoots")
        let first = try servers.share(place, .read)
        #expect(try servers.share(place, .read) === first)
        server.name = "Renamed"
        servers.update([server])
        #expect(!first.isClosed, "a new name keeps the connections")
        server.plan = .oneAtATime
        servers.update([server])
        #expect(first.isClosed)
        let second = try servers.share(place, .read)
        #expect(second !== first && !second.isClosed)
        servers.update([])
        #expect(second.isClosed)
        #expect(code { _ = try servers.share(place, .read) } == ENODEV)
    }

    /// An ID pinned for the first time closes the share too: its
    /// connections were made without it, and the new ones refuse another
    /// server. So does any later change of the pin.
    @Test func aFirstPinRemakesTheConnectionsPinned() throws {
        let passwords = ServerPasswords(keychain: MemoryPasswords())
        let servers = SMBServers(passwords: passwords)
        var server = SavedServer(host: "127.0.0.1", port: 9, user: "editor")
        servers.update([server])
        try passwords.signedIn(server, password: "secret")
        let place = SMBLocation(server: server.id, share: "Shoots")
        let unpinned = try servers.share(place, .read)
        #expect((unpinned.reads.connections + unpinned.writes.connections).allSatisfy { $0.expectedServerGuid == nil })
        server.serverID = String(repeating: "41", count: 16)
        servers.update([server])
        #expect(unpinned.isClosed)
        let pinned = try servers.share(place, .read)
        #expect((pinned.reads.connections + pinned.writes.connections).allSatisfy { $0.expectedServerGuid == server.serverID })
        server.serverID = "00112233445566778899aabbccddeeff"
        servers.update([server])
        #expect(pinned.isClosed)
    }
}
