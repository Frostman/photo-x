import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import Synchronization

/// What putting our sidecar over the one in the target changes, for a photo
/// whose images there are the same.
public struct SidecarChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The rating, reject or label.
        case score(from: Score, to: Score)
        /// The same rating and label, something else differs.
        case otherEdits
        /// Only when it was saved.
        case dateOnly
        /// One of them can't be read as a sidecar.
        case unreadable
    }

    public var stem: String
    /// The sidecar's name there.
    public var name: String
    public var kind: Kind
    /// The one there has edits ours doesn't: they'd be lost.
    public var losesEdits: Bool

    public init(stem: String, name: String, kind: Kind, losesEdits: Bool) {
        self.stem = stem
        self.name = name
        self.kind = kind
        self.losesEdits = losesEdits
    }

    init(stem: String, name: String, _ found: SidecarComparison?) {
        self.stem = stem
        self.name = name
        losesEdits = found?.losesEdits ?? false
        if let found {
            let from = found.theirs.score, to = found.ours.score
            // A label or rating PhotoX doesn't know counts as another edit.
            kind = from != to ? .score(from: from, to: to) : found.otherwiseDiffers ? .otherEdits : .dateOnly
        } else {
            kind = .unreadable
        }
    }

    /// The sidecars to compare: of photos whose conflict is only that.
    public struct Pair: Sendable, Hashable {
        public var stem: String
        public var ours: PhotoFile
        public var theirs: FileFingerprint
    }

    /// Reads both sidecars of each pair, `lanes` at a time; those not read
    /// (stopped) are left out.
    public static func compare(_ pairs: [Pair], from source: URL, in target: URL, using fs: any FileSystem, lanes: Int = 8,
                               progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in },
                               shouldStop: @escaping @Sendable () -> Bool = { false }) async -> [Pair: SidecarChange] {
        guard !pairs.isEmpty else { return [:] }
        let lanes = min(max(1, lanes), pairs.count), done = Counter()
        return await withTaskGroup(of: [Pair: SidecarChange].self) { group in
            for lane in 0 ..< lanes {
                group.addTask {
                    await BlockingIO.run {
                        var found: [Pair: SidecarChange] = [:]
                        for i in stride(from: lane, to: pairs.count, by: lanes) {
                            if shouldStop() { break }
                            let pair = pairs[i]
                            let ours = read(pair.ours.url(in: source), fs)
                            let theirs = read(target.appending(path: pair.theirs.name, directoryHint: .notDirectory), fs)
                            let compared = ours.flatMap { a in theirs.flatMap { SidecarComparison(ours: a, theirs: $0) } }
                            found[pair] = SidecarChange(stem: pair.stem, name: pair.theirs.name, compared)
                            progress(done.next(), pairs.count)
                        }
                        return found
                    }
                }
            }
            var all: [Pair: SidecarChange] = [:]
            for await some in group { all.merge(some) { a, _ in a } }
            return all
        }
    }

    private final class Counter: Sendable {
        private let n = Mutex(0)
        func next() -> Int { n.withLock { $0 += 1; return $0 } }
    }

    /// The whole file; nil when it can't be read (then it's said so).
    private static func read(_ url: URL, _ fs: any FileSystem) -> Data? {
        try? fs.read(url, offset: 0, length: SidecarComparison.maxSize)
    }
}

extension TargetCheck {
    /// The sidecars that differ of photos whose images don't.
    public var sidecarPairs: [SidecarChange.Pair] {
        changed.filter { !$0.replacesImage }.flatMap { conflict in
            conflict.files.filter { $0.role == .sidecar }.compactMap { ours in
                Self.find(ours, in: conflict.there).map { .init(stem: conflict.stem, ours: ours, theirs: $0) }
            }
        }
    }

    /// The photos are the same ones, and only sidecars differ: nothing to
    /// say about photos.
    public var onlySidecarsDiffer: Bool { !conflicts.isEmpty && conflicts.allSatisfy { $0.kind == .changed && !$0.replacesImage } }
}
