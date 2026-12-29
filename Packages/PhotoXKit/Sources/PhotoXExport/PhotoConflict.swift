import PhotoXFiles
import PhotoXModel

/// What the user chose for the conflicts an export found, after both
/// confirmations. Nothing is ever done to a conflict they didn't see.
public enum ConflictChoice: Sendable, Equatable, CaseIterable {
    /// What's there stays; photos whose name another photo has are left out.
    case skip
    /// The files of the same photos that differ (mostly their sidecars).
    case replaceChanged
    /// Those, and other photos that have an exported photo's name.
    case replaceAll

    public func replaces(_ conflict: PhotoConflict) -> Bool {
        guard conflict.canReplace else { return false }
        return switch self {
        case .skip: false
        case .replaceChanged: conflict.kind == .changed
        case .replaceAll: true
        }
    }
}

/// A photo whose files in the target aren't the ones exported. A photo and
/// its sidecar are one: replacing its image never leaves an old sidecar
/// beside the new one, whoever's it was.
public struct PhotoConflict: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The same photo, some of its files different.
        case changed
        /// Another photo has its name (or what's there can't be told).
        case otherPhoto
    }

    /// `Photo.id`.
    public var id: String
    /// What the photo is called in the target.
    public var stem: String
    public var kind: Kind
    /// Files there that ours would go over, by their names there.
    public var overwritten: [String]
    /// Sidecars there that would be deleted, since ours don't go over them.
    /// Export deletes nothing else.
    public var removed: [String]
    /// What's there under the photo's name that ours can't go over and that
    /// isn't a sidecar: the photo can't be replaced.
    public var inTheWay: [String]
    /// Everything there under the photo's name.
    let there: Set<FileFingerprint>
    /// What Replace copies: of another photo's name all of ours, with the
    /// images there that weren't asked for, so none of theirs stays.
    let files: [ExportFile]
    /// An image (or a clip's full video) there is replaced: no sidecar there
    /// may outlive it.
    public let replacesImage: Bool

    public var canReplace: Bool { inTheWay.isEmpty }
    /// Only its sidecar differs.
    var isOnlySidecar: Bool { kind == .changed && !replacesImage && overwritten.allSatisfy(ExportName.isSidecar) }

    /// The conflict the user said yes to, unchanged on both sides: a rating
    /// changed since is another change than the one they saw.
    func isSame(as other: PhotoConflict) -> Bool {
        id == other.id && files == other.files && kind == other.kind && there == other.there && overwritten == other.overwritten && removed == other.removed
            && inTheWay == other.inTheWay
    }
}

/// One exported photo against what the target has under its name.
struct PhotoAssessment {
    var identical: [ExportFile] = []
    /// The same files as they are there.
    var identicalThere: [FileFingerprint] = []
    /// Not there, and free to go when there's no conflict. With a skipped
    /// one too, unless an image is part of it: then nothing goes.
    var missing: [ExportFile] = []
    var differing: [TargetCheck.Difference] = []
    var conflict: PhotoConflict?

    /// `own`: the files there are this photo's, `same` those that are the
    /// same file under another date. `odd`: folders and files that can't be
    /// read under its name.
    init(_ item: ExportPlan.Item, there: Set<FileFingerprint>, odd: [String], own: Bool, same: Set<FileFingerprint>) {
        func isSidecar(_ name: String) -> Bool { PhotoFile.Role(fileName: name) == .sidecar && ExportName.isSidecar(name) }
        let names = there.map(\.name).sorted()
        guard own, odd.isEmpty else {
            let theirs = Set(names.map { $0.lowercased() })
            let more = item.images.filter { image in
                theirs.contains(image.name.lowercased()) && !item.files.contains { $0.name.lowercased() == image.name.lowercased() }
            }
            let files = more + item.files
            let overwritten = files.compactMap { TargetCheck.find($0, in: there)?.name }
            let left = names.filter { !overwritten.contains($0) }
            conflict = PhotoConflict(id: item.id, stem: item.target, kind: .otherPhoto, overwritten: overwritten.sorted(),
                                     removed: left.filter(isSidecar), inTheWay: left.filter { !isSidecar($0) } + odd.sorted(),
                                     there: there, files: files, replacesImage: true)
            return
        }
        var over: [ExportFile] = [], ours: Set<String> = []   // names there
        for file in item.files {
            if let found = TargetCheck.find(file, in: there) {
                if TargetCheck.same(file.fingerprint, found) || same.contains(found) {
                    identical.append(file)
                    identicalThere.append(found)
                    ours.insert(found.name)
                } else {
                    differing.append(TargetCheck.Difference(ours: file.fingerprint, theirs: found))
                    over.append(file)
                }
            } else {
                missing.append(file)
            }
        }
        guard !over.isEmpty else { return }
        let image = over.contains(where: \.role.isMain), overwritten = differing.map(\.theirs.name)
        conflict = PhotoConflict(id: item.id, stem: item.target, kind: .changed, overwritten: overwritten.sorted(),
                                 removed: image ? names.filter { isSidecar($0) && !overwritten.contains($0) && !ours.contains($0) } : [],
                                 inTheWay: [], there: there,
                                 files: item.files.filter { file in over.contains(file) || missing.contains(file) }, replacesImage: image)
        // An image that differs is skipped with all of its photo: no
        // sidecar goes beside a copy that isn't ours.
        if image { missing = [] }
    }
}
