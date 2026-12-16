/// Identifies one file's contents without reading them: its name, size and
/// modification time, as the Mac app's index cache does. A re-index compares
/// fingerprints to tell which files changed.
///
/// The time is kept in nanoseconds since 1970 as the file system reports it,
/// so a round trip through a saved index compares exactly. Its precision
/// depends on the volume (exFAT cards: 10 ms).
public struct FileFingerprint: Hashable, Sendable, Codable {
    public var name: String
    public var size: Int64
    public var modificationTimeNanos: Int64

    public init(name: String, size: Int64, modificationTimeNanos: Int64) {
        self.name = name
        self.size = size
        self.modificationTimeNanos = modificationTimeNanos
    }

    /// Modification times this close are the same (exFAT keeps 10 ms, FAT
    /// 2 s, and copies to some shares round or drift).
    public static let timeTolerance: Int64 = 2_000_000_000

    /// Same size, and modification times within `timeTolerance` (the name
    /// isn't compared).
    public func sameContents(as other: FileFingerprint) -> Bool {
        size == other.size && abs(modificationTimeNanos - other.modificationTimeNanos) <= Self.timeTolerance
    }
}
