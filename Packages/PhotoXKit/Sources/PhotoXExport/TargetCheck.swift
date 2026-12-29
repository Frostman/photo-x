import PhotoXModel

/// What's already in the target folder, against what an export would copy,
/// photo by photo. The same photo's file with the same name (any case),
/// size and modification time (within 2 s: cards keep times coarsely), or
/// an image of the same size and capture time, is the same file: skipped.
/// Anything else under a photo's name is a conflict
/// (`PhotoConflict`), and the user decides.
public struct TargetCheck: Sendable, Equatable {
    /// Visible files already there, their total size and the newest one's
    /// modification time (nanoseconds since 1970).
    public var existingFiles: Int
    public var existingBytes: Int64
    public var newest: Int64?
    /// Planned files already there unchanged (names as planned).
    public var identical: [String]
    /// Planned files whose name is taken by a different file of the same photo.
    public var differing: [Difference]
    /// Photos that need the user's choice, in the plan's order.
    public var conflicts: [PhotoConflict]
    /// Photos left out because they share a name with each other
    /// (`Day 1/DSC00001`): no one folder can take them.
    public var sameNamed: [String]
    /// What was in the target under each exported photo's name, by
    /// lowercased stem. The run looks at a photo again when that changed.
    let seen: [String: Set<FileFingerprint>]
    let owners: TargetOwners
    /// Names in the way, by photo ID: folders, unreadable files, links to
    /// nowhere.
    let odd: [String: Set<String>]
    /// Files to copy whatever is chosen, by photo ID.
    private let missing: [String: [ExportFile]]
    private let order: [String]

    public struct Difference: Sendable, Equatable {
        public var ours: FileFingerprint
        public var theirs: FileFingerprint
    }

    /// Modification times this close are the same (`FileFingerprint.timeTolerance`).
    public static let timeTolerance = FileFingerprint.timeTolerance

    /// `owners`: whose what's there is (`Exporter.read`).
    public init(_ plan: ExportPlan, listing: Exporter.Listing, owners: TargetOwners) {
        let existing = listing.files, names = TargetNames(plan.items)
        existingFiles = existing.count
        existingBytes = existing.reduce(0) { $0 + $1.size }
        newest = existing.map(\.modificationTimeNanos).max()
        let there = Dictionary(grouping: existing) { names.stem($0.name) }
        let folders = Dictionary(grouping: listing.folders) { names.stem($0) }
        let unreadable = Dictionary(grouping: listing.unreadable.map(\.name)) { names.stem($0) }
        var odd: [String: Set<String>] = [:]
        var identical: [String] = [], differing: [Difference] = [], conflicts: [PhotoConflict] = [], sameNamed: [String] = []
        var seen: [String: Set<FileFingerprint>] = [:], missing: [String: [ExportFile]] = [:], order: [String] = []
        for item in plan.items {
            let theirs = Set(there[item.key] ?? [])
            seen[item.key] = theirs
            if plan.sameNamed.contains(item.id) {
                sameNamed.append(item.place)
                continue
            }
            let inTheWay = Set((folders[item.key] ?? []).filter(item.uses) + (unreadable[item.key] ?? []))
            if !inTheWay.isEmpty { odd[item.id] = inTheWay }
            let found = PhotoAssessment(item, there: theirs, odd: Array(inTheWay), own: !owners.others.contains(item.claim), same: owners.same)
            identical += found.identical.map(\.name)
            differing += found.differing
            if let conflict = found.conflict { conflicts.append(conflict) }
            order.append(item.id)
            missing[item.id] = found.missing
        }
        self.identical = identical
        self.differing = differing
        self.conflicts = conflicts
        self.sameNamed = sameNamed
        self.seen = seen
        self.owners = owners
        self.odd = odd
        self.missing = missing
        self.order = order
    }

    /// The files an export with `choice` copies.
    public func files(_ choice: ConflictChoice) -> [ExportFile] {
        let conflicts = Dictionary(uniqueKeysWithValues: conflicts.map { ($0.id, $0) })
        return order.flatMap { id in
            if let conflict = conflicts[id], choice.replaces(conflict) { return conflict.files }
            return missing[id] ?? []
        }
    }

    public var changed: [PhotoConflict] { conflicts.filter { $0.kind == .changed } }
    public var otherPhotos: [PhotoConflict] { conflicts.filter { $0.kind == .otherPhoto } }

    /// Something is skipped or replaced, or may be: the user is asked twice.
    public var asksTwice: Bool { !conflicts.isEmpty || !sameNamed.isEmpty }

    /// The file there under `file`'s name, in any case; the same one when a
    /// share holds two spellings.
    static func find(_ file: ExportFile, in there: some Sequence<FileFingerprint>) -> FileFingerprint? {
        let named = there.filter { $0.name.lowercased() == file.name.lowercased() }.sorted { $0.name < $1.name }
        return named.first { same(file.fingerprint, $0) } ?? named.first
    }

    public static func same(_ a: FileFingerprint, _ b: FileFingerprint) -> Bool {
        a.sameContents(as: b)
    }

    public var isEmpty: Bool { existingFiles == 0 }
}
