import Foundation
import Security
import Synchronization

/// Where saved servers' passwords are kept.
protocol PasswordStore: Sendable {
    /// Nil when there's none. Throws only when the store can't be read
    /// (then the password is never treated as gone).
    func password(for id: UUID) throws -> String?
    func save(_ password: String, for id: UUID, server: SavedServer) throws
    func remove(for id: UUID) throws
}

/// One Keychain item per saved server (a generic password, account = the
/// saved server's own ID), so two saved servers with the same address and
/// user never share one, and editing the address needs no move. Readable
/// after the first unlock (a rating saved with the phone locked can still
/// connect), on this device only (no iCloud Keychain, SR7). Written only
/// after a sign-in that worked; never removed because a read failed.
struct KeychainPasswords: PasswordStore {
    static let service = "PhotoX server"

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: id.uuidString.lowercased(),
         kSecAttrSynchronizable as String: kCFBooleanFalse!]
    }

    func password(for id: UUID) throws -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    func save(_ password: String, for id: UUID, server: SavedServer) throws {
        let data = Data(password.utf8)
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(id) as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(id).merging(fields) { _, new in new }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    func remove(for id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String {
        let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error"
        return "Keychain: \(text) (\(status))"
    }
}

/// Passwords kept only while PhotoX runs (Remember Password off, and tests).
final class MemoryPasswords: PasswordStore {
    private let passwords = Mutex<[UUID: String]>([:])

    init() {}

    func password(for id: UUID) throws -> String? { passwords.withLock { $0[id] } }
    func save(_ password: String, for id: UUID, server: SavedServer) throws { passwords.withLock { $0[id] = password } }
    func remove(for id: UUID) throws { _ = passwords.withLock { $0.removeValue(forKey: id) } }
}

/// The two stores together: the Keychain for servers that remember their
/// password, memory for the rest (and always memory first, so a password
/// typed this launch works even before it's in the Keychain).
final class ServerPasswords: Sendable {
    let keychain: any PasswordStore
    let memory = MemoryPasswords()

    init(keychain: any PasswordStore = KeychainPasswords()) {
        self.keychain = keychain
    }

    func password(for server: SavedServer) throws -> String? {
        if let typed = try memory.password(for: server.id) { return typed }
        return server.remembersPassword ? try keychain.password(for: server.id) : nil
    }

    /// After a sign-in that worked: kept in memory, and in the Keychain
    /// when the server remembers it (else any Keychain copy is removed).
    func signedIn(_ server: SavedServer, password: String) throws {
        try memory.save(password, for: server.id, server: server)
        if server.remembersPassword {
            try keychain.save(password, for: server.id, server: server)
        } else {
            try keychain.remove(for: server.id)
        }
    }

    /// Remove Server: both copies.
    func remove(_ id: UUID) throws {
        try memory.remove(for: id)
        try keychain.remove(for: id)
    }
}
