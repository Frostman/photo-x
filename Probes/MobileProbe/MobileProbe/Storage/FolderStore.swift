import CryptoKit
import Foundation

/// Short, stable tag for a name or path, so reports can tell folders and
/// volumes apart without spelling them out. Unsalted: a guessable name
/// (e.g. "Untitled") can be confirmed, so it's obfuscation, not secrecy.
func privacyHash(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
}

/// What iOS says about the volume a folder lives on (test 2). Names and
/// UUIDs are hashed; only the filesystem type and flags are kept as is.
struct VolumeIdentity: Codable, Sendable, Equatable {
    /// Localized description, e.g. "ExFAT" (varies by device language).
    var fileSystem: String?
    /// Non-localized filesystem type from statfs (e.g. "exfat", "apfs", "lifs").
    var fsType: String?
    var isRemovable: Bool?
    var isInternal: Bool?
    var isLocal: Bool?
    var uuidHash: String?
    /// Network shares only (not local, mounted from `//server/share`): a
    /// hash of that mount source. Files' SMB mounts have no volume UUID, so
    /// this is what tells one share from another.
    var mountHash: String?
    var nameHash: String?
    var capacityGB: Double?

    static func of(_ url: URL) -> VolumeIdentity {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedFormatDescriptionKey, .volumeIsRemovableKey, .volumeIsInternalKey,
            .volumeIsLocalKey, .volumeUUIDStringKey, .volumeNameKey, .volumeTotalCapacityKey,
        ]
        let v = try? url.resourceValues(forKeys: keys)
        return VolumeIdentity(
            fileSystem: v?.volumeLocalizedFormatDescription,
            fsType: fsTypeName(url),
            isRemovable: v?.volumeIsRemovable,
            isInternal: v?.volumeIsInternal,
            isLocal: v?.volumeIsLocal,
            uuidHash: v?.volumeUUIDString.map(privacyHash),
            mountHash: v?.volumeIsLocal == false ? shareSource(url).map(privacyHash) : nil,
            nameHash: v?.volumeName.map(privacyHash),
            capacityGB: v?.volumeTotalCapacity.map { (Double($0) / 1e9 * 10).rounded() / 10 })
    }

    /// What tells this volume apart from any other: the volume UUID, or for
    /// a network share without one, its mount source (`mnt:` + hash).
    var identity: String? { uuidHash ?? mountHash.map { "mnt:" + $0 } }

    /// Where the folder lives, for an icon: a network share, a card or
    /// USB drive, or the device's own storage.
    var kind: (label: String, symbol: String) {
        if isLocal == false { return ("network share", "network") }
        if isRemovable == true || isInternal == false { return ("card or USB drive", "sdcard") }
        return ("this device", "iphone")
    }

    /// Same volume as `other`: same identity, and for a share (known only by
    /// its name) the same volume name too. Size isn't compared: a NAS pool
    /// without quotas reports a size that drifts.
    func sameVolume(as other: VolumeIdentity) -> Bool {
        guard let id = identity, id == other.identity else { return false }
        return !id.hasPrefix("mnt:") || nameHash == other.nameHash
    }

    /// `//user@server/share` for a non-local mount; nil for anything else
    /// (a local device path like /dev/disk4s1 is reused by the next card).
    static func shareSource(_ url: URL) -> String? {
        var s = statfs()
        guard statfs(url.path, &s) == 0, s.f_flags & UInt32(MNT_LOCAL) == 0 else { return nil }
        let source = withUnsafeBytes(of: &s.f_mntfromname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        return isShareSource(source) ? source : nil
    }

    /// A network share's mount source: `//user@server/share` (macOS style)
    /// or `scheme://[user@]server/share` (what the iOS Files app's SMB
    /// client reports). Only ever used for mounts without MNT_LOCAL; cards
    /// and USB drives are local and have a volume UUID.
    ///
    /// The source must look like a network address, not a device: a known
    /// share scheme or a `user@` part, and never a `diskN…` host (a card's
    /// lifs source is `scheme://diskNsM/LABEL`-like and has no `user@`).
    static func isShareSource(_ source: String) -> Bool {
        let parts = source.hasPrefix("//")
            ? source.dropFirst(2).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            : (source.range(of: "://").map { source[$0.upperBound...] } ?? "")
                .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let authority = String(parts[0])
        let host = authority.split(separator: "@").last.map(String.init) ?? authority
        if host.range(of: #"^disk[0-9]+(s[0-9]+)*$"#, options: .regularExpression) != nil { return false }
        if source.hasPrefix("//") { return true }
        let scheme = source.prefix { $0 != ":" }.lowercased()
        return ["smb", "cifs", "afp", "nfs"].contains(scheme) || authority.contains("@")
    }

    private static func fsTypeName(_ url: URL) -> String? {
        var s = statfs()
        guard statfs(url.path, &s) == 0 else { return nil }
        return withUnsafeBytes(of: &s.f_fstypename) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}

/// A folder the user picked, kept as a bookmark so test 1 can check
/// whether it reopens after relaunch, replug, reboot and sleep.
struct SavedFolder: Codable, Sendable, Identifiable {
    let id: UUID
    let folderHash: String
    let bookmark: Data
    let addedAt: Date
    var volume: VolumeIdentity
    /// The folder's last two path components ("DCIM/100MSDCF"), shown on
    /// screen only (never in a report). Nil for folders saved by older builds.
    var displayName: String?

    /// On-screen name: the folder's own name, or its hash for older entries.
    var title: String { displayName ?? "Folder \(folderHash)" }
}

/// One reopen attempt (test 1), with the volume seen at that moment (test 2).
struct ReopenCheck: Codable, Sendable {
    let at: Date
    let folderHash: String
    /// "ok", "ok-stale", "resolve-failed", "access-denied", "list-failed",
    /// "not-a-folder". Stale bookmarks are deliberately NOT renewed, so
    /// repeated checks show how bookmarks decay.
    let result: String
    let error: String?
    var volume: VolumeIdentity?
    let volumeChanged: Bool?
    /// Listing time, measured only by the explicit reopen check.
    let listMs: Double?
}

/// Persists picked folders and reopen checks in the app's own storage
/// (Application Support), never next to the photos.
@MainActor
final class FolderStore {
    private(set) var folders: [SavedFolder] = []
    private(set) var checks: [ReopenCheck] = []
    /// Folders whose "Write XMP" switch is on (off for every new folder).
    private(set) var writable: Set<UUID> = []

    /// The saved-folder list in Application Support (never the picked folder).
    private let storeURL: URL = {
        let dir = URL.applicationSupportDirectory.appending(path: "PhotoXProbe", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "folders.json")
    }()

    private struct Stored: Codable {
        var schema = 1
        var folders: [SavedFolder]
        var checks: [ReopenCheck]
        /// Optional so files from earlier builds still decode.
        var writable: [UUID]?
    }

    init() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        if let s = try? JSONDecoder().decode(Stored.self, from: data) {
            folders = s.folders
            checks = s.checks
            writable = Set(s.writable ?? []).intersection(s.folders.map(\.id))
        } else {
            // A newer/older schema: keep the old data for inspection rather
            // than silently dropping saved folders and reboot-persistence data.
            try? data.write(to: storeURL.deletingPathExtension().appendingPathExtension("unreadable.json"))
        }
    }

    private func save() {
        let data = try? JSONEncoder().encode(Stored(folders: folders, checks: checks, writable: writable.sorted { $0.uuidString < $1.uuidString }))
        try? data?.write(to: storeURL, options: .atomic)
    }

    /// Adds a folder from the picker. The caller holds security-scoped
    /// access while this runs.
    func add(_ folder: URL) throws -> SavedFolder {
        let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let hash = privacyHash(folder.path)
        let volume = VolumeIdentity.of(folder)
        // Re-picking the same folder on the same volume keeps its id (and its
        // Write XMP switch and XMP test records).
        // Only the same volume keeps the id (and its Write XMP switch).
        let id = folders.first { $0.folderHash == hash && $0.volume.sameVolume(as: volume) }?.id ?? UUID()
        let name = folder.pathComponents.suffix(2).joined(separator: "/")
        let saved = SavedFolder(id: id, folderHash: hash, bookmark: bookmark, addedAt: .now, volume: volume,
                                displayName: name.isEmpty ? nil : name)
        // Same folder on the same volume replaces the old entry; two cards
        // with the same label and folder layout stay separate.
        folders.removeAll { $0.folderHash == saved.folderHash && $0.volume.identity == saved.volume.identity }
        // The same share saved by a build without share identities (nil):
        // replaced, with its Write XMP switch off.
        folders.removeAll { $0.folderHash == saved.folderHash && $0.volume.identity == nil && $0.volume.isLocal == false }
        folders.insert(saved, at: 0)
        save()
        return saved
    }

    func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
        writable.remove(id)
        save()
    }

    func setWritable(_ id: UUID, _ on: Bool) {
        if on { writable.insert(id) } else { writable.remove(id) }
        save()
    }

    /// Resolves a saved bookmark off the main thread. With `list: true`
    /// (the explicit reopen check) it also lists and times the folder;
    /// `run()` passes false so the run's own listing stays cold.
    /// On success returns the URL with security-scoped access STARTED;
    /// the caller must call `stopAccessingSecurityScopedResource()`.
    func reopen(_ folder: SavedFolder, list: Bool) async -> (url: URL?, check: ReopenCheck) {
        let outcome = await Task.detached(priority: .userInitiated) { Self.resolve(folder, list: list) }.value
        let check = ReopenCheck(at: .now, folderHash: folder.folderHash, result: outcome.result,
                                error: outcome.error, volume: outcome.volume,
                                volumeChanged: outcome.volume.map { $0 != folder.volume },
                                listMs: outcome.listMs)
        checks.append(check)
        if checks.count > 200 { checks.removeFirst(checks.count - 200) }
        save()
        return (outcome.url, check)
    }

    private struct Outcome: Sendable {
        var url: URL?
        var result: String
        var error: String?
        var volume: VolumeIdentity?
        var listMs: Double?
    }

    private nonisolated static func resolve(_ folder: SavedFolder, list: Bool) -> Outcome {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        } catch {
            return Outcome(result: "resolve-failed", error: describe(error))
        }
        guard url.startAccessingSecurityScopedResource() else {
            return Outcome(result: "access-denied")
        }
        let volume = VolumeIdentity.of(url)
        var listMs: Double?
        if list {
            let clock = ContinuousClock()
            let t = clock.now
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: url.path)
                listMs = (ms(clock.now - t) * 100).rounded() / 100
            } catch {
                url.stopAccessingSecurityScopedResource()
                return Outcome(result: "list-failed", error: describe(error), volume: volume)
            }
        } else if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            url.stopAccessingSecurityScopedResource()
            return Outcome(result: "not-a-folder", volume: volume)
        }
        return Outcome(url: url, result: stale ? "ok-stale" : "ok", volume: volume, listMs: listMs)
    }

    /// Quick reachability check for the drive-return watcher: resolves the
    /// bookmark and releases access immediately. Lists nothing, reads no
    /// files, records nothing.
    nonisolated static func isReachable(_ folder: SavedFolder) -> Bool {
        var stale = false
        // Never mount anything or show UI just to answer "is it back?".
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return false }
        defer { url.stopAccessingSecurityScopedResource() }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Error domain + code, then the underlying errors' domain + code (up to
    /// 3 levels). Never localized descriptions: those can contain paths.
    nonisolated static func describe(_ error: Error) -> String {
        var parts: [String] = []
        var e: NSError? = error as NSError
        while let cur = e, parts.count < 4 {
            parts.append("\(cur.domain) \(cur.code)")
            e = cur.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " ← ")
    }
}
