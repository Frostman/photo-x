import Foundation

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

    /// Times are kept within this many nanoseconds of 1970 (about 1843 to
    /// 2096), so a server's or a card's odd dates (1601, after 2262) can't
    /// overflow here or in `sameContents`.
    public static let timeLimit: Int64 = 4_000_000_000_000_000_000

    /// Nanoseconds since 1970 from a file system's seconds and nanoseconds,
    /// clamped to `timeLimit`.
    public static func nanos(seconds: Int64, nanoseconds: Int64) -> Int64 {
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !overflow else { return seconds < 0 ? -timeLimit : timeLimit }
        let (sum, overflow2) = whole.addingReportingOverflow(nanoseconds)
        guard !overflow2 else { return nanoseconds < 0 ? -timeLimit : timeLimit }
        return min(max(sum, -timeLimit), timeLimit)
    }

    /// Nanoseconds since 1970 from a date (rounded), clamped to `timeLimit`.
    public static func nanos(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1e9).rounded()
        guard value.isFinite else { return value < 0 ? -timeLimit : timeLimit }
        return Int64(min(max(value, -Double(timeLimit)), Double(timeLimit)))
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
