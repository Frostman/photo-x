import Foundation

/// A folder or file on a saved server, as a URL the rest of PhotoX passes
/// around like a file URL: `photox-smb://<server id>/<share>/<path…>`.
/// The host is the saved server's own ID (`SavedServer.id`), never its
/// address, user or password: these URLs end up in the journal of unsaved
/// ratings and in Labs' history.
struct SMBLocation: Hashable, Sendable {
    static let scheme = "photox-smb"

    var server: UUID
    /// Lowercase: SMB share names ignore case, and one folder must have one
    /// URL (the journal of unsaved ratings matches folders by it), however
    /// the share was typed or listed.
    var share: String
    /// The path inside the share, "/"-separated, no leading or trailing
    /// "/" ("" for the share's top level).
    var path: String

    init(server: UUID, share: String, path: String = "") {
        self.server = server
        self.share = share.lowercased()
        self.path = path.split(separator: "/").joined(separator: "/")
    }

    /// The location of a URL made by `url`, or nil for any other URL.
    init?(_ url: URL) {
        guard url.scheme == Self.scheme, let host = url.host(), let id = UUID(uuidString: host) else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard let share = parts.first, !share.isEmpty else { return nil }
        guard !parts.contains(where: { $0 == "." || $0 == ".." || $0.contains("\\") }) else { return nil }
        self.init(server: id, share: share, path: parts.dropFirst().joined(separator: "/"))
    }

    var url: URL {
        var url = URL(string: "\(Self.scheme)://\(server.uuidString.lowercased())/")!
        url.append(path: share)
        for part in path.split(separator: "/") { url.append(path: String(part)) }
        return url
    }

    /// The last path component (the share's name at its top level).
    var name: String { path.split(separator: "/").last.map(String.init) ?? share }

    func appending(_ name: String) -> SMBLocation {
        SMBLocation(server: server, share: share, path: path.isEmpty ? name : path + "/" + name)
    }

    static func isServerURL(_ url: URL) -> Bool { url.scheme == scheme }
}

extension URL {
    /// What folder claims, read-only folders and the like key a folder by:
    /// the file path for file URLs, the whole URL otherwise (a server
    /// folder's path alone doesn't say which server it's on). Server
    /// folders compare without case, as SMB names do.
    var folderKey: String {
        if isFileURL { return standardizedFileURL.path }
        if let location = SMBLocation(self) { return location.url.absoluteString.lowercased() }
        return absoluteString
    }
}
