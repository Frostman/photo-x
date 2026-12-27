import Foundation
import PhotoXModel
import PhotoXSMB

/// Small rules shared by everything that talks to a saved server: which
/// names are photos, which paths PhotoX sends, what an error means, how a
/// server's ID reads.
enum SMBSupport {
    /// `SMBPool.use` rethrows untyped: its errors are the connection's.
    nonisolated static func smb(_ error: any Error) -> SMBError {
        error as? SMBError ?? SMBError(operation: "smb", name: "", code: EIO, message: "\(error)")
    }

    /// A RAW or HIF/JPG file (not hidden).
    nonisolated static func isPhoto(_ name: String) -> Bool {
        guard !name.hasPrefix("."), let role = PhotoFile.Role(fileName: name) else { return false }
        return role == .raw || role == .compressed
    }

    /// A path inside the share without empty parts, "/"-joined ("" for its
    /// top level); nil if a part is ".", "..", or has "\\", ":" or NUL.
    nonisolated static func cleanPath(_ path: String) -> String? {
        let parts = path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") && !$0.contains("\0") })
        else { return nil }
        return parts.joined(separator: "/")
    }

    static func explain(_ error: SMBError) -> String {
        // libsmb2's own refusals over encryption carry no server status.
        let message = error.message.lowercased()
        if message.contains("encryption") || message.contains("cipher") {
            return "The server requires encryption PhotoX can’t do (\(error.message)). PhotoX encrypts with AES-128-CCM over SMB 3."
        }
        switch error.status {
        case SMBStatus.logonFailure: return "The server refused the user name or password."
        case let status where SMBStatus.signInRefusals.contains(status):
            return "The server refused the sign-in: \(SMBStatus.name(status) ?? "not allowed")."
        case SMBStatus.badNetworkName: return "The server has no share by that name."
        case SMBStatus.accessDenied:
            return "Access denied. The user may not have access to this share, or the server requires an encryption cipher PhotoX doesn’t have (it has AES-128-CCM only)."
        default: break
        }
        if error.disconnected {
            return "Couldn’t reach the server (\(error.description)). Check the address and port, and that Local Network is on for PhotoX in Settings → Apps → PhotoX."
        }
        return error.description
    }

    /// A server ID's bytes as text, when most of them are printable ASCII
    /// (a name padded with zeros); nil for a random ID. Such an ID isn't
    /// unique, and changes when the server is renamed.
    static func serverIDText(_ hex: String) -> String? {
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex, let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex),
              let byte = UInt8(hex[i ..< next], radix: 16) {
            bytes.append(byte)
            i = next
        }
        let printable = bytes.filter { (0x20 ..< 0x7F).contains($0) }
        guard printable.count >= 4, bytes.allSatisfy({ $0 == 0 || (0x20 ..< 0x7F).contains($0) }) else { return nil }
        return String(decoding: printable, as: UTF8.self)
    }

    /// A server ID's 32 hex digits in groups of 8, so two can be compared
    /// by eye.
    static func groupedServerID(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 8).map { i in
            String(hex.dropFirst(i).prefix(8))
        }.joined(separator: " ")
    }
}
