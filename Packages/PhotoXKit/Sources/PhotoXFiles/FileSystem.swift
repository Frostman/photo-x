import Foundation
import PhotoXModel

/// Every file access PhotoXKit makes goes through this protocol, so tests can
/// swap in a fake (see `PhotoXTestSupport`) and count or fail reads.
///
/// Read side only. The write sides are separate protocols with their own
/// narrow rules: `SidecarFileSystem` (only the sidecar writer uses it) and
/// `ExportFileSystem` (only the exporter uses it, never on the shoot's own
/// folder).
public protocol FileSystem: Sendable {
    /// Names of the entries directly inside `folder`, unsorted, unfiltered
    /// (hidden files and AppleDouble `._*` included). One directory read; no
    /// per-file attribute lookups.
    func names(in folder: URL) throws(FileSystemError) -> [String]

    /// Name, size and modification time of `file`: one attribute lookup.
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint

    /// Up to `length` bytes starting at `offset`; shorter only at the end of
    /// the file (empty past it). A huge `length` reads to the end without
    /// allocating more than the file holds.
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data

    /// Whether `url` is a folder (false when it can't be told). Export's
    /// listing of its target leaves folders out.
    func isFolder(_ url: URL) -> Bool
}

extension FileSystem {
    /// A local file's kind, read from the volume.
    public func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }
}

public struct FileSystemError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Operation: String, Sendable {
        case list, attributes, open, read
        // Write side (sidecars, and export into a folder the user picks).
        case volume, create, write, sync, rename, remove
        /// The export target is refused (it's the photos' own folder).
        case target
    }

    public var operation: Operation
    /// Last path component only: errors end up in the UI and in logs.
    public var name: String
    /// POSIX errno (`ENOENT`, `EIO`, …).
    public var code: Int32

    public init(_ operation: Operation, name: String, code: Int32) {
        self.operation = operation
        self.name = name
        self.code = code
    }

    public var description: String {
        "\(operation.rawValue) \(name): \(String(cString: strerror(code))) (errno \(code))"
    }
}
