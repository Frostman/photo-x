import PhotoXModel

/// What's already in the target folder, against what an export would copy.
/// A file there with the same name (any case), size and modification time
/// (within 2 s: cards keep times coarsely) is the same file: skipped. Same
/// name otherwise: it differs, and the user decides.
public struct TargetCheck: Sendable, Equatable {
    /// Visible files already there, their total size and the newest one's
    /// modification time (nanoseconds since 1970).
    public var existingFiles: Int
    public var existingBytes: Int64
    public var newest: Int64?
    /// Planned files already there unchanged (names as planned).
    public var identical: [String]
    /// Planned files whose name is taken by a different file.
    public var differing: [Difference]

    public struct Difference: Sendable, Equatable {
        public var ours: FileFingerprint
        public var theirs: FileFingerprint
    }

    /// Modification times this close are the same (exFAT keeps 10 ms, FAT
    /// 2 s, and copies to some shares round).
    public static let timeTolerance: Int64 = 2_000_000_000

    public init(planned: [PhotoFile], existing: [FileFingerprint]) {
        var there: [String: FileFingerprint] = [:]
        for file in existing { there[file.name.lowercased()] = file }
        existingFiles = existing.count
        existingBytes = existing.reduce(0) { $0 + $1.size }
        newest = existing.map(\.modificationTimeNanos).max()
        var identical: [String] = [], differing: [Difference] = []
        for file in planned {
            guard let theirs = there[file.name.lowercased()] else { continue }
            if Self.same(file.fingerprint, theirs) {
                identical.append(file.name)
            } else {
                differing.append(Difference(ours: file.fingerprint, theirs: theirs))
            }
        }
        self.identical = identical
        self.differing = differing
    }

    public static func same(_ a: FileFingerprint, _ b: FileFingerprint) -> Bool {
        a.size == b.size && abs(a.modificationTimeNanos - b.modificationTimeNanos) <= timeTolerance
    }

    public var isEmpty: Bool { existingFiles == 0 }

    /// Lowercased names to skip because they're there already.
    public var identicalNames: Set<String> { Set(identical.map { $0.lowercased() }) }
    public var differingNames: Set<String> { Set(differing.map { $0.ours.name.lowercased() }) }
}
