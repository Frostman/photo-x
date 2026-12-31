import Darwin
import Foundation

/// What PhotoX can tell about an open folder, for display: where it is
/// (the path inside its card, share or this device), the volume and, for
/// a network share, the server. Read only; nothing is written.
public struct FolderDetails: Sendable, Equatable {
    public var kind: FolderLocation.Kind
    /// Where the path starts: the card's or share's name, "On My iPad",
    /// "iCloud Drive"; nil when the folder isn't under a known place.
    public var place: String?
    /// Folders from that place down to this one (this one last).
    public var folders: [String]
    /// The folder's path on this device, as iOS gives it.
    public var fullPath: String
    /// The volume's name ("Untitled", the share's name).
    public var volumeName: String?
    /// The file system: "ExFAT", "APFS", "SMB" (as iOS describes it).
    public var fileSystem: String?
    public var capacity: Int64?
    public var free: Int64?
    public var readOnly: Bool
    /// A network share's server, the user it's connected as and the share,
    /// from its mount source (never a password).
    public var server: String?
    public var user: String?
    public var share: String?

    public init(kind: FolderLocation.Kind, place: String?, folders: [String], fullPath: String, volumeName: String? = nil,
                fileSystem: String? = nil, capacity: Int64? = nil, free: Int64? = nil, readOnly: Bool = false,
                server: String? = nil, user: String? = nil, share: String? = nil) {
        self.kind = kind
        self.place = place
        self.folders = folders
        self.fullPath = fullPath
        self.volumeName = volumeName
        self.fileSystem = fileSystem
        self.capacity = capacity
        self.free = free
        self.readOnly = readOnly
        self.server = server
        self.user = user
        self.share = share
    }

    /// `place › folder › … › folder`.
    public var path: String { ([place].compactMap(\.self) + folders).joined(separator: " › ") }

    /// Reads the folder's volume in one go (blocks on a stuck share: call
    /// off the main actor). When the volume can't be read (a share that just
    /// dropped), the kind and place come from the path alone.
    public static func of(_ folder: URL, deviceName: String, appHome: String = NSHomeDirectory()) -> FolderDetails {
        let url = URL(fileURLWithPath: folder.path, isDirectory: true)
        let keys = FolderLocation.keys.union([.volumeURLKey, .volumeLocalizedFormatDescriptionKey,
                                              .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeIsReadOnlyKey])
        let values = try? url.resourceValues(forKeys: keys)
        let kind = values == nil ? Self.kind(path: url.path) : FolderLocation.kind(values)
        let volumeName = FolderLocation.name(url, kind, values)
        var source: String?
        var s = statfs()
        if statfs(url.path, &s) == 0, s.f_flags & UInt32(MNT_LOCAL) == 0 {
            let type = withUnsafeBytes(of: &s.f_fstypename) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            // Only an SMB mount source reads as //user@server/share.
            if type == "smbfs" {
                source = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            }
        }
        let where_ = Self.place(path: url.path, kind: kind, volumeRoot: values?.volume?.path,
                                volumeName: volumeName, deviceName: deviceName, appHome: appHome)
        let mount = source.flatMap(Self.mountSource)
        return FolderDetails(kind: kind, place: where_.place, folders: where_.folders, fullPath: url.path,
                             volumeName: volumeName, fileSystem: values?.volumeLocalizedFormatDescription,
                             capacity: values?.volumeTotalCapacity.map(Int64.init),
                             free: values?.volumeAvailableCapacity.map(Int64.init),
                             readOnly: values?.volumeIsReadOnly ?? false,
                             server: mount?.server, user: mount?.user, share: mount?.share)
    }

    /// The kind from the path alone, for a volume that can't be read: the
    /// Files app mounts shares and drives under LiveFiles.
    static func kind(path: String) -> FolderLocation.Kind {
        if path.contains("/LiveFiles/com.apple.filesystems.smbclientd/") { return .networkShare }
        if path.contains("/LiveFiles/") { return .card }
        return .onDevice
    }

    /// Where a path starts and the folders after it. Cards and shares start
    /// at their volume's root, named by the volume. Folders on this device
    /// start at the Files app's places ("On My iPad", "iCloud Drive"), so
    /// the long container paths iOS uses stay out of sight.
    public static func place(path: String, kind: FolderLocation.Kind, volumeRoot: String?, volumeName: String?,
                             deviceName: String, appHome: String? = nil) -> (place: String?, folders: [String]) {
        func parts(_ s: Substring) -> [String] { s.split(separator: "/").map(String.init) }
        // /private/var and /var are the same place.
        let path = Self.unprivate(path)
        /// What follows `marker` when the path starts with it (after
        /// /var/mobile), as a whole path component: a folder of the same
        /// name deeper down doesn't count.
        // The device's mobile home: /var/mobile, or in the simulator
        // …/CoreSimulator/Devices/<id>/data.
        var homes = ["/var/mobile", ""]
        if let sim = path.range(of: "/CoreSimulator/Devices/") {
            let rest = path[sim.upperBound...]
            if let slash = rest.firstIndex(of: "/"), rest[slash...].hasPrefix("/data") {
                homes.insert(String(path[..<slash]) + "/data", at: 0)
            }
        }
        func after(_ marker: String) -> Substring? {
            for base in homes where path.hasPrefix(base + marker) {
                let rest = path.dropFirst((base + marker).count)
                if rest.isEmpty { return "" }
                if rest.hasPrefix("/") { return rest.dropFirst() }
            }
            return nil
        }
        /// What follows `<prefix>/<id>/<name>`, for container paths.
        func inContainer(_ prefix: String, _ name: String?) -> (id: String, rest: [String])? {
            guard let rest = after(prefix) else { return nil }
            var all = parts(rest)
            guard !all.isEmpty else { return nil }
            let id = all.removeFirst()
            if let name {
                guard all.first == name else { return nil }
                all.removeFirst()
            }
            return (id, all)
        }
        if kind != .onDevice, let root = volumeRoot.map({ Self.unprivate(Self.trimmed($0)) }), root != "/",
           path == root || path.hasPrefix(root + "/") {
            let rest = path.dropFirst(root.count)
            return (volumeName ?? FolderName.of(URL(filePath: root, directoryHint: .isDirectory)), parts(rest))
        }
        if let rest = after("/Library/LiveFiles") {
            // A card or share whose volume couldn't be read: the provider,
            // for a share a mount ID, then the share or card itself.
            let all = parts(rest)
            let start = all.first?.hasSuffix("smbclientd") == true ? 2 : 1
            if all.count > start {
                let mount = path.dropLast(all.dropFirst(start + 1).reduce(0) { $0 + $1.count + 1 })
                return (FolderName.of(URL(filePath: String(mount), directoryHint: .isDirectory)), Array(all.dropFirst(start + 1)))
            }
            return (nil, [])
        }
        if let shared = inContainer("/Containers/Shared/AppGroup", "File Provider Storage") {
            // The Files app's own On My iPad (other apps' older providers may
            // keep files here too; unverified).
            return ("On My \(deviceName)", shared.rest)
        }
        if let rest = after("/Library/Mobile Documents/com~apple~CloudDocs") {
            return ("iCloud Drive", parts(rest))
        }
        if let rest = after("/Library/Mobile Documents") {
            // An app's own iCloud folder: iCloud~com~maker~App/Documents/…
            var all = parts(rest)
            if let app = all.first {
                all.removeFirst()
                if all.first == "Documents" { all.removeFirst() }
                let name = app.split(separator: "~").last.map(String.init) ?? app
                return ("iCloud Drive", [name] + all)
            }
        }
        if var app = inContainer("/Containers/Data/Application", nil) {
            // PhotoX's own storage, or another app's On My iPad folder
            // (its Documents is what Files shows).
            let home = appHome.map { Self.unprivate(Self.trimmed($0)) }
            if let home, path == home || path.hasPrefix(home + "/") { return ("PhotoX", app.rest) }
            if app.rest.first == "Documents" { app.rest.removeFirst() }
            return ("On My \(deviceName)", app.rest)
        }
        return (nil, parts(Substring(path)))
    }

    /// A share's mount source (`//user@server/share`, `smb://user:secret@server/share`)
    /// split up; any password is dropped.
    public static func mountSource(_ source: String) -> (server: String, user: String?, share: String?)? {
        var rest = Substring(source)
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        while rest.hasPrefix("/") { rest = rest.dropFirst() }
        // The authority ends at the first "/"; the user is before its last "@".
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        var authority = rest[..<slash]
        let path = rest[slash...].drop(while: { $0 == "/" })
        var user: String?
        if let at = authority.lastIndex(of: "@") {
            let name = authority[..<at].prefix(while: { $0 != ":" })
            user = name.isEmpty ? nil : String(name).removingPercentEncoding ?? String(name)
            authority = authority[authority.index(after: at)...]
        }
        guard !authority.isEmpty else { return nil }
        let server = String(authority).removingPercentEncoding ?? String(authority)
        // A ":" in the server is only ever a port or an IPv6 address; anything
        // else is a mangled source (a password with a "/"): show nothing.
        if server.contains(":"), !server.hasPrefix("["),
           server.split(separator: ":").last.map({ !$0.allSatisfy(\.isNumber) }) ?? true || server.filter({ $0 == ":" }).count > 1 {
            return nil
        }
        let share = path.isEmpty ? nil : String(path).removingPercentEncoding ?? String(path)
        return (server, user, share)
    }

    static func unprivate(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
