import Foundation
import Observation

/// The saved servers, in the user's order, kept as JSON in Application
/// Support (passwords are in `ServerPasswords`). Saved after every change,
/// atomically; a file that can't be read is left alone and the list starts
/// empty, so nothing the user saved is overwritten by a bad read.
@MainActor @Observable
final class ServerStore {
    private(set) var servers: [SavedServer] = []
    /// The file couldn't be read: the list is empty, and saving is off so
    /// the file stays as it was.
    private(set) var unreadable: String?
    @ObservationIgnored let url: URL?
    /// Told the whole list after every change (the connections follow it).
    @ObservationIgnored var onChange: (([SavedServer]) -> Void)?

    init(url: URL? = ServerStore.defaultURL) {
        self.url = url
        guard let url else { return }
        do {
            let data = try Data(contentsOf: url)
            servers = try JSONDecoder().decode(File.self, from: data).servers
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // None saved yet.
        } catch {
            unreadable = "\(error)"
        }
    }

    nonisolated static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "PhotoX/servers.json")
    }

    private struct File: Codable {
        var version = 1
        var servers: [SavedServer]
    }

    func server(_ id: UUID) -> SavedServer? { servers.first { $0.id == id } }

    /// Adds `server`, or replaces the saved one with its ID.
    func save(_ server: SavedServer) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            servers[i] = server
        } else {
            servers.append(server)
        }
        write()
    }

    /// Changes the saved server `id` in place (nothing if it's gone).
    func update(_ id: UUID, _ change: (inout SavedServer) -> Void) {
        guard let i = servers.firstIndex(where: { $0.id == id }) else { return }
        var server = servers[i]
        change(&server)
        guard server != servers[i] else { return }
        servers[i] = server
        write()
    }

    func remove(_ id: UUID) {
        servers.removeAll { $0.id == id }
        write()
    }

    func move(from source: IndexSet, to destination: Int) {
        servers.move(fromOffsets: source, toOffset: destination)
        write()
    }

    private func write() {
        onChange?(servers)
        guard let url, unreadable == nil else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(File(servers: servers))
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // The list in memory stays; the next change tries again.
        }
    }
}
