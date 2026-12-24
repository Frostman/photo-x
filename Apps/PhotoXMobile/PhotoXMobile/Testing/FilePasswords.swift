#if DEBUG
import Foundation
import Synchronization

/// UI tests' stand-in for the Keychain: remembered passwords in a file in
/// the app's temp directory, so a relaunch keeps them as the Keychain would
/// (`TestLaunch.passwords`). Never used outside UI tests.
final class FilePasswords: PasswordStore {
    private let url: URL
    private let lock = Mutex<Void>(())

    init(url: URL) { self.url = url }

    private func load() -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
    }

    private func change(_ body: (inout [String: String]) -> Void) throws {
        try lock.withLock { _ in
            var all = load()
            body(&all)
            try JSONEncoder().encode(all).write(to: url, options: .atomic)
        }
    }

    func password(for id: UUID) throws -> String? { lock.withLock { _ in load()[id.uuidString] } }
    func save(_ password: String, for id: UUID, server: SavedServer) throws { try change { $0[id.uuidString] = password } }
    func remove(for id: UUID) throws { try change { $0[id.uuidString] = nil } }
}
#endif
