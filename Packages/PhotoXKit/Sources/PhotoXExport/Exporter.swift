import Foundation
import PhotoXFiles
import PhotoXModel
import Synchronization

/// Copies a plan's photos from the shoot's folder into a target folder the
/// user picked. The originals are only read. A photo and its sidecar are
/// one: files of two photos that share a name are never mixed, a replaced
/// photo never keeps an old sidecar, and a sidecar never goes without its
/// photo. All of a photo's files are first written to their temp names,
/// flushed, given the originals' modification times, then renamed into
/// place, a moment apart: no file is ever half-written, a stop leaves
/// nothing of the photo in hand, and one that fails between two of those
/// renames is named in the outcome (`unfinished`).
/// What's there already is touched only as the user confirmed it.
public enum Exporter {
    /// What's in the target: its visible files (not folders), and export's
    /// temp files left by an interrupted run (never removed; shown).
    public struct Listing: Sendable, Equatable {
        public var files: [FileFingerprint]
        public var leftovers: [String]
        /// Folders, and files whose attributes can't be read (with why; a
        /// link to nowhere is `ENOENT`): not counted, but their names are taken.
        public var folders: [String]
        public var unreadable: [FileSystemError]

        public init(files: [FileFingerprint], leftovers: [String], folders: [String] = [], unreadable: [FileSystemError] = []) {
            self.files = files
            self.leftovers = leftovers
            self.folders = folders
            self.unreadable = unreadable
        }
    }

    /// The target as an export needs it: what's there, and whose.
    public struct Reading: Sendable, Equatable {
        public var listing: Listing
        public var owners: TargetOwners

        public init(listing: Listing, owners: TargetOwners) {
            self.listing = listing
            self.owners = owners
        }
    }

    /// Reads `target` for `items` (read only), hidden files left out: the
    /// size and date of every file, and the capture time of every image (of
    /// a clip's videos, their ID) under one of the items' names. `lanes` files at a time; `progress`
    /// gets how many of how many are done, a few times a second. Blocks:
    /// not for the cooperative pool. A file under a photo's name that can't be looked up is an
    /// error, unless it's just not ours to read: then the photo is left out.
    public static func read(_ target: URL, for items: [ExportPlan.Item], using fs: any FileSystem, lanes: Int = 8,
                            progress: (_ done: Int, _ total: Int) -> Void = { _, _ in },
                            shouldStop: () -> Bool = { false }) throws(FileSystemError) -> Reading {
        // Everything in one go where the listing holds it (a saved server),
        // else a lookup per name.
        let known = try fs.entries(in: target)
        let names = if let known { known.map(\.fingerprint.name) } else { try fs.names(in: target) }
        let visible = names.indices.filter { !names[$0].hasPrefix(".") }
        let timed = Set(items.filter { $0.captureTime != nil || $0.clipID != nil }.map(\.key)), named = TargetNames(items)
        let keys = Set(items.map(\.key)), found = Found(count: names.count)
        BlockingIO.each(visible.count, lanes: lanes, tick: { done in
            progress(done, visible.count)
            return !shouldStop() && !found.failed
        }) { n in
            let i = visible[n], name = names[i], url = target.appending(path: name, directoryHint: .notDirectory)
            do throws(FileSystemError) {
                let entry = if let known { known[i] } else { try fs.entry(url) }
                found.set(i, entry)
                if !entry.isFolder, timed.contains(named.stem(name)), named.tells(name) {
                    found.set(i, identity: try TargetPhotos.reader(in: target, using: fs)(entry.fingerprint))
                }
            } catch {
                // About the drive or share, and it matters to a photo: ends it.
                let matters = !error.cantTell && error.code != ENOENT && keys.contains(named.stem(name))
                found.fail(i, FileSystemError(error.operation, name: name, code: error.code), ends: matters)
            }
        }
        if let error = found.error { throw error }
        // Never part of a folder as if it were all of it.
        if shouldStop() { throw FileSystemError(.list, name: target.lastPathComponent, code: ECANCELED) }
        var listing = Listing(files: [], leftovers: names.filter(ExportName.isTemp)), identities: [String: FileIdentity] = [:]
        for i in visible {
            if let error = found.errors[i] {
                listing.unreadable.append(error)
            } else if let entry = found.entries[i] {
                if entry.isFolder { listing.folders.append(names[i]) } else { listing.files.append(entry.fingerprint) }
                if let identity = found.identities[i] { identities[names[i]] = identity }
            }
        }
        // Not there after all: removed meanwhile, or the whole folder is
        // gone (a card pulled: listing it again says so).
        if listing.unreadable.contains(where: { $0.code == ENOENT }) {
            let still = Set(try fs.names(in: target))
            listing.unreadable.removeAll { $0.code == ENOENT && !still.contains($0.name) }
        }
        return Reading(listing: listing, owners: owners(items, in: listing, identities: identities))
    }

    /// Whose the files under `items`' names are, as listed and read.
    private static func owners(_ items: [ExportPlan.Item], in listing: Listing, identities: [String: FileIdentity]) -> TargetOwners {
        let names = TargetNames(items)
        let there = Dictionary(grouping: listing.files) { names.stem($0.name) }
        let folders = Dictionary(grouping: listing.folders) { names.stem($0) }
        let unreadable = Set(listing.unreadable.map { names.stem($0.name) })
        var owners = TargetOwners()
        for item in items {
            if unreadable.contains(item.key) || folders[item.key]?.contains(where: item.uses) == true {
                owners.others.insert(item.claim)
            } else if let theirs = there[item.key] {
                // Everything was read already: nothing here can fail.
                if let same = try? TargetPhotos.own(item, there: theirs, names: names, identity: { (file) throws(FileSystemError) in identities[file.name] }) {
                    owners.same.formUnion(same.same)
                    owners.own.insert(item.claim)
                    if same.certain { owners.certain.insert(item.claim) }
                    if same.copied { owners.copied.insert(item.claim) }
                } else {
                    owners.others.insert(item.claim)
                }
            }
        }
        return owners
    }

    /// What the lanes found, by the name's place in the listing.
    private final class Found: Sendable {
        private struct State {
            var entries: [FolderEntry?]
            var identities: [Int: FileIdentity] = [:]
            var errors: [Int: FileSystemError] = [:]
            var error: FileSystemError?
        }

        private let state: Mutex<State>
        init(count: Int) { state = Mutex(State(entries: Array(repeating: nil, count: count))) }
        var entries: [FolderEntry?] { state.withLock { $0.entries } }
        var identities: [Int: FileIdentity] { state.withLock { $0.identities } }
        var errors: [Int: FileSystemError] { state.withLock { $0.errors } }
        var error: FileSystemError? { state.withLock { $0.error } }
        var failed: Bool { error != nil }
        func set(_ i: Int, _ entry: FolderEntry) { state.withLock { $0.entries[i] = entry } }
        func set(_ i: Int, identity: FileIdentity?) { state.withLock { $0.identities[i] = identity } }
        func fail(_ i: Int, _ error: FileSystemError, ends: Bool) {
            state.withLock {
                $0.errors[i] = error
                if ends { $0.error = $0.error ?? error }
            }
        }
    }

    public struct Progress: Sendable, Equatable {
        public var filesDone = 0
        public var filesTotal = 0
        public var bytesDone: Int64 = 0
        public var bytesTotal: Int64 = 0
        /// The file being copied.
        public var current: String?
        /// What `filesDone` of `filesTotal` counts.
        public var phase = Phase.copying

        public enum Phase: Int, Sendable, Comparable {
            public static func < (a: Phase, b: Phase) -> Bool { a.rawValue < b.rawValue }

            /// The files there under the photos' names are looked at once
            /// more, before anything is copied.
            case looking
            case copying
            /// All copied: the target is being checked (`ExportCheck`).
            case checking
        }

        public init(filesDone: Int = 0, filesTotal: Int = 0, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, current: String? = nil) {
            self.filesDone = filesDone
            self.filesTotal = filesTotal
            self.bytesDone = bytesDone
            self.bytesTotal = bytesTotal
            self.current = current
        }

        /// `files` won't be copied after all.
        fileprivate mutating func leaveOut(_ files: [ExportFile]) {
            filesTotal -= files.count
            bytesTotal -= files.reduce(0) { $0 + $1.fingerprint.size }
        }
    }

    public struct Outcome: Sendable, Equatable {
        public var copied = 0
        public var bytes: Int64 = 0
        /// Copied over a different file of the same name, as the user confirmed.
        public var replaced = 0
        /// Of those, sidecars of photos that were there already and stayed.
        public var updatedSidecars = 0
        /// Already there unchanged.
        public var identical = 0
        /// Old sidecars of replaced photos, deleted as the user confirmed.
        public var removed = 0
        /// Files there that the user chose to keep (their names there).
        public var kept: [String] = []
        /// Stems of photos left out as the user confirmed: another photo has
        /// their name, or an image of theirs is kept as it is there.
        public var leftOut: [String] = []
        /// Photos left out because they share a name (`TargetCheck.sameNamed`).
        public var sameNamed: [String] = []
        /// Stems of photos with a conflict the user hasn't seen (it turned up
        /// since): not touched, for them to review.
        public var unconfirmed: [String] = []
        /// Stems of photos partly there: a name was taken, or the drive or
        /// share failed, in the instant they were put in place. Of a photo
        /// being replaced its old sidecar can be gone already. For the user
        /// to review too.
        public var unfinished: [String] = []
        /// What should be in the target now: the files copied, and those
        /// found there already (not what the user chose to leave).
        public var expected: [ExpectedFile] = []
        /// The look at the target afterwards; nil when the export stopped or
        /// failed (the next one compares anyway).
        public var check: ExportCheck.Result?
        public var stopped = false
        /// Why the export stopped early, for the page.
        public var failure: String?

        public init() {}
    }

    public struct ExportError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Copies `plan`'s photos from `source` into `target`, under the names
    /// the plan gives them; the originals are only read. `check` is the
    /// target as the page read it, `confirmed` the conflicts the user said
    /// yes to (twice) and `choice` what they chose for them. Every photo's
    /// name is looked at again first, once more before it's copied when the
    /// target was last listed longer than `relist` ago (another device can
    /// add photos while a long export runs), and before anything there is
    /// replaced: a conflict that isn't one of `confirmed`, as it was then,
    /// leaves its photo untouched. `shouldStop` is asked before each photo
    /// and file and between chunks; a stop leaves nothing of the photo in
    /// hand. The first error ends the export too, keeping what's done.
    public static func run(_ plan: ExportPlan, from source: URL, to target: URL,
                           check: TargetCheck, confirmed: [PhotoConflict], choice: ConflictChoice,
                           read: any FileSystem, write: any ExportFileSystem, chunk: Int = 4 << 20, lanes: Int = 8,
                           relist: Duration = .seconds(10),
                           progress: (Progress) -> Void = { _ in }, shouldStop: () -> Bool = { false }) -> Outcome {
        var outcome = Outcome()
        var state = Progress()
        let confirmed = Dictionary(uniqueKeysWithValues: confirmed.map { ($0.id, $0) })
        do {
            let look = try Look(target: target, fs: write, check: check, named: TargetNames(plan.items), relist: relist)
            look.readAhead(plan.items, lanes: lanes, progress: { done, total in
                var p = Progress(filesDone: done, filesTotal: total)
                p.phase = .looking
                progress(p)
            }, shouldStop: shouldStop)
            var queue: [Queued] = []
            for item in plan.items {
                if shouldStop() {
                    outcome.stopped = true
                    break
                }
                if plan.sameNamed.contains(item.id) {
                    outcome.sameNamed.append(item.place)
                    continue
                }
                let names = look.names(item), found = try look.at(item, names, ahead: true)
                outcome.identical += found.identical.count
                var photo = Queued(item: item, files: found.missing, names: names)
                if let conflict = found.conflict {
                    guard let seen = confirmed[item.id], seen.isSame(as: conflict) else {
                        outcome.identical -= found.identical.count
                        outcome.unconfirmed.append(item.target)
                        continue
                    }
                    if choice.replaces(conflict) {
                        photo.files = conflict.files
                        photo.replacing = conflict
                    } else if conflict.kind == .otherPhoto {
                        outcome.leftOut.append(item.target)
                    } else {
                        outcome.kept += conflict.overwritten
                        // An image is kept: nothing else of the photo goes.
                        if conflict.replacesImage { outcome.leftOut.append(item.target) }
                    }
                }
                outcome.expected += expected(found, item)
                if !photo.files.isEmpty { queue.append(photo) }
            }
            if outcome.stopped {
                progress(state)
                return outcome
            }
            state = Progress(filesTotal: queue.reduce(0) { $0 + $1.files.count }, bytesTotal: queue.reduce(0) { $0 + $1.bytes })
            progress(state)
            try write.withExportFolder(target, from: source) { folder in
                let free = try folder.availableBytes()
                guard state.bytesTotal <= free else {
                    throw ExportError(description: "Not enough space: it needs \(Self.size(state.bytesTotal)), and \(Self.size(free)) is free.")
                }
                if let most = folder.largestFile, let big = queue.lazy.flatMap(\.files).first(where: { $0.fingerprint.size > most }) {
                    throw ExportError(description: "\(big.name) is \(Self.size(big.fingerprint.size)), and this drive’s format (FAT32) can’t hold files over \(Self.size(most)). Nothing was copied.")
                }
                do {
                    for var photo in queue {
                        if shouldStop() {
                            outcome.stopped = true
                            break
                        }
                        let names = try look.namesNow(photo.item)
                        if names != photo.names {
                            // Something came or went since: only what's
                            // still missing goes, and no new conflict does.
                            let found = try look.at(photo.item, names)
                            let left = found.conflict == nil && photo.replacing == nil ? photo.files.filter(found.missing.contains) : []
                            if found.conflict != nil || photo.replacing != nil {
                                outcome.unconfirmed.append(photo.item.target)
                            } else {
                                outcome.identical += photo.files.count - left.count
                                outcome.expected += expected(found, photo.item).filter { new in
                                    !outcome.expected.contains { $0.fingerprint.name == new.fingerprint.name }
                                }
                            }
                            state.leaveOut(photo.files.filter { !left.contains($0) })
                            photo.files = left
                            photo.names = names
                            progress(state)
                            if left.isEmpty { continue }
                        }
                        try copy(photo, from: source, into: folder, look: look, read: read, chunk: chunk, outcome: &outcome, state: &state,
                                 progress: progress, shouldStop: shouldStop)
                        if outcome.stopped { break }
                    }
                } catch {
                    // What's done stays: flush it to the device before saying why.
                    try? folder.sync()
                    throw error
                }
                do {
                    try folder.sync()
                } catch {
                    throw ExportError(description: "The files were copied, but the drive didn’t confirm they’re saved (\(error)). Export again to check them.")
                }
            }
        } catch let error as FileSystemError where error.isSameFolder {
            outcome.failure = "That’s the folder that’s open, or one inside it. Choose another one."
        } catch let error as FileSystemError {
            outcome.failure = "Couldn't export: \(error)."
        } catch {
            outcome.failure = "\(error)"
        }
        state.current = nil
        progress(state)
        return outcome
    }

    private static func expected(_ found: PhotoAssessment, _ item: ExportPlan.Item) -> [ExpectedFile] {
        zip(found.identical, found.identicalThere).map {
            ExpectedFile(fingerprint: $1, role: $0.role, captureTime: item.captureTime, clipID: item.clipID, copied: false)
        }
    }

    /// One photo's files to copy, its images first.
    private struct Queued {
        var item: ExportPlan.Item
        var files: [ExportFile]
        /// What was in the target under the photo's name when it was queued.
        var names: Set<String>
        /// The confirmed conflict the files go over.
        var replacing: PhotoConflict?
        var bytes: Int64 { files.reduce(0) { $0 + $1.fingerprint.size } }
    }

    /// Looks at the target as it is now.
    private final class Look {
        let target: URL
        let fs: any ExportFileSystem
        let check: TargetCheck
        let named: TargetNames
        let relist: Duration
        /// The target's visible names, by the photo they belong to, and when
        /// they were listed.
        private var there: [String: Set<String>] = [:]
        private var listed = ContinuousClock.now
        /// What the names were at the start (`readAhead`).
        private var ahead: [String: Result<FolderEntry, FileSystemError>] = [:]

        init(target: URL, fs: any ExportFileSystem, check: TargetCheck, named: TargetNames, relist: Duration) throws(FileSystemError) {
            self.target = target
            self.named = named
            self.fs = fs
            self.check = check
            self.relist = relist
            try list()
        }

        private func list() throws(FileSystemError) {
            listed = .now
            let names: [String]
            if let entries = try fs.entries(in: target) {
                ahead = Dictionary(entries.map { ($0.fingerprint.name, .success($0)) }, uniquingKeysWith: { a, _ in a })
                names = entries.map(\.fingerprint.name)
            } else {
                names = try fs.names(in: target)
            }
            there = Dictionary(grouping: names.filter { !$0.hasPrefix(".") }, by: named.stem).mapValues(Set.init)
        }

        /// Looks up what's there under the items' names, several at a time,
        /// for `at(_:_:ahead:)`: one by one, thousands take a while on a share.
        func readAhead(_ items: [ExportPlan.Item], lanes: Int, progress: (_ done: Int, _ total: Int) -> Void, shouldStop: () -> Bool) {
            let names = Set(items.map(\.key)).flatMap { there[$0] ?? [] }.filter { ahead[$0] == nil }
            let found = Mutex<[String: Result<FolderEntry, FileSystemError>]>([:]), target = target, fs = fs
            BlockingIO.each(names.count, lanes: lanes, tick: { progress($0, names.count); return !shouldStop() }) { i in
                let result: Result<FolderEntry, FileSystemError>
                do throws(FileSystemError) {
                    result = .success(try fs.entry(target.appending(path: names[i], directoryHint: .notDirectory)))
                } catch {
                    result = .failure(error)
                }
                found.withLock { $0[names[i]] = result }
            }
            ahead.merge(found.withLock { $0 }) { _, new in new }
        }

        private func entry(_ name: String, ahead useAhead: Bool) throws(FileSystemError) -> FolderEntry {
            if useAhead, let known = ahead[name] { return try known.get() }
            return try fs.entry(target.appending(path: name, directoryHint: .notDirectory))
        }

        /// The same files as the page saw: a listing and a lookup can round
        /// a date differently on some servers.
        private static func same(_ there: Set<FileFingerprint>, _ seen: Set<FileFingerprint>) -> Bool {
            there == seen || there.count == seen.count && there.allSatisfy { a in
                seen.contains { $0.name == a.name && $0.size == a.size && abs($0.modificationTimeNanos - a.modificationTimeNanos) < 1_000_000_000 }
            }
        }

        /// The names under `item`'s, as last listed.
        func names(_ item: ExportPlan.Item) -> Set<String> { there[item.key] ?? [] }

        /// The same, listed again when that's longer than `relist` ago; at
        /// most a second ago when it has to be `fresh`.
        func namesNow(_ item: ExportPlan.Item, fresh: Bool = false) throws(FileSystemError) -> Set<String> {
            if ContinuousClock.now - listed >= (fresh ? min(relist, .seconds(1)) : relist) { try list() }
            return names(item)
        }

        /// `item` against the files there now under `names`. One that's gone
        /// isn't there; a folder, or a file that isn't ours to read, is in
        /// the way; any other error ends the export. `ahead`: as they were
        /// at the start, not looked up again.
        func at(_ item: ExportPlan.Item, _ names: Set<String>, ahead: Bool = false) throws(FileSystemError) -> PhotoAssessment {
            let seen = check.seen[item.key] ?? [], identity = TargetPhotos.reader(in: target, using: fs)
            var again = true
            while true {
                var there: Set<FileFingerprint> = [], odd: [String] = []
                for name in names {
                    do throws(FileSystemError) {
                        let entry = try entry(name, ahead: ahead && again)
                        if !entry.isFolder {
                            there.insert(entry.fingerprint)
                        } else if item.uses(name) {
                            odd.append(name)
                        }
                    } catch where error.code == ENOENT {
                        // Gone; or a link to nowhere, as the page saw it.
                        if check.odd[item.id]?.contains(name) == true { odd.append(name) }
                    } catch where error.cantTell {
                        odd.append(name)
                    }
                }
                if Self.same(there, seen) { there = seen }
                do throws(FileSystemError) {
                    let same: Set<FileFingerprint>? = if !odd.isEmpty { nil }
                        else if there.isEmpty { [] }
                        else if there == seen { check.owners.others.contains(item.claim) ? nil : check.owners.same }
                        else { try TargetPhotos.own(item, there: Array(there), names: named, identity: identity)?.same }
                    return PhotoAssessment(item, there: there, odd: odd, own: same != nil, same: same ?? [])
                } catch where error.code == ENOENT && again {
                    again = false   // one was removed just then: once more
                }
            }
        }
    }

    /// Copies one photo's files: all of them to temp files first (that can
    /// take a while), then, after a last look at what's there, into place,
    /// the sidecar last.
    private static func copy(_ photo: Queued, from source: URL, into folder: any ExportFolder, look: Look,
                             read: any FileSystem, chunk: Int, outcome: inout Outcome, state: inout Progress,
                             progress: (Progress) -> Void, shouldStop: () -> Bool) throws {
        /// Each file's name in the target: a replaced one keeps the spelling
        /// it has there (a server that tells cases apart would keep both).
        let files = photo.files.map { file in
            (file: file, name: photo.replacing.flatMap { TargetCheck.find(file, in: $0.there)?.name } ?? file.name)
        }
        var temps: [String] = [], written: [FileFingerprint] = []
        defer { for name in temps { try? folder.removeTemp(for: name) } }
        for (file, name) in files {
            if shouldStop() {
                outcome.stopped = true
                return
            }
            state.current = file.name
            progress(state)
            temps.append(name)
            guard let print = try stage(file, as: name, from: source, into: folder, read: read, chunk: chunk, state: &state,
                                        progress: progress, shouldStop: shouldStop) else {
                outcome.stopped = true
                return
            }
            written.append(print)
        }

        func leave() {
            outcome.unconfirmed.append(photo.item.target)
            state.filesTotal -= files.count
            progress(state)
        }
        // This run has put nothing of the photo there yet: another name
        // under it is someone else's. Before an image there is replaced that
        // takes a fresh look; a sidecar alone just goes over the one there.
        let names = try look.namesNow(photo.item, fresh: photo.replacing?.replacesImage == true)
        if let conflict = photo.replacing {
            // Exactly what the user confirmed, or nothing.
            let now = try look.at(photo.item, names).conflict
            guard now?.isSame(as: conflict) == true else { return leave() }
        } else if names != photo.names || !files.contains(where: \.file.role.isMain) {
            // Something came since, or a sidecar goes alone: then its photo
            // has to be there still.
            let now = try look.at(photo.item, names)
            guard now.conflict == nil, photo.files.allSatisfy(now.missing.contains),
                  files.contains(where: \.file.role.isMain) || now.identical.contains(where: \.role.isMain) else { return leave() }
        }
        // From here on the photo isn't as it was: anything that goes wrong
        // names it.
        var touched = photo.files.count < photo.item.files.count
        do {
            // The old sidecar goes first, so it's never beside the new image.
            if let conflict = photo.replacing, conflict.replacesImage {
                for old in conflict.overwritten where PhotoFile.Role(fileName: old) == .sidecar {
                    touched = true
                    try folder.removeSidecar(old)
                }
                for old in conflict.removed {
                    touched = true
                    try folder.removeSidecar(old)
                    outcome.removed += 1
                }
            }
            for (i, (file, name)) in files.enumerated() {
                let over = photo.replacing?.overwritten.contains(name) == true
                // A rename whose answer was lost may have happened.
                if over { touched = true }
                guard try folder.commit(name, replacing: over) != .taken else {
                    // Taken in this very moment: nothing more of the photo goes.
                    if touched { outcome.unfinished.append(photo.item.target) } else { outcome.unconfirmed.append(photo.item.target) }
                    state.filesTotal -= files.count - i
                    progress(state)
                    return
                }
                touched = true
                temps.removeAll { $0 == name }
                outcome.copied += 1
                outcome.bytes += file.fingerprint.size
                outcome.expected.append(ExpectedFile(fingerprint: written[i], role: file.role, captureTime: photo.item.captureTime,
                                                     clipID: photo.item.clipID, copied: true))
                if over { outcome.replaced += 1 }
                if over, photo.replacing?.replacesImage == false, file.role == .sidecar { outcome.updatedSidecars += 1 }
                state.filesDone += 1
                progress(state)
            }
        } catch {
            if touched { outcome.unfinished.append(photo.item.target) }
            throw error
        }
    }

    /// Writes `file` to its temp file, finished but not in place, and says
    /// what it wrote (under `name`); nil when stopped. The caller removes
    /// the temp file unless it's committed.
    private static func stage(_ file: ExportFile, as name: String, from source: URL, into folder: any ExportFolder,
                              read: any FileSystem, chunk: Int, state: inout Progress,
                              progress: (Progress) -> Void, shouldStop: () -> Bool) throws -> FileFingerprint? {
        let url = file.url(in: source)
        let fresh = try read.fingerprint(of: url)
        // A sidecar may have been saved again since it was looked up: it's
        // copied as it is now. A photo's image never changes.
        guard fresh.size == file.fingerprint.size || file.role == .sidecar else { throw changed(file.source.name) }
        let writer = try folder.begin(name, size: fresh.size)
        do {
            var offset: Int64 = 0
            while offset < fresh.size {
                if shouldStop() {
                    writer.close()
                    return nil
                }
                let data = try read.read(url, offset: offset, length: chunk)
                if data.isEmpty { break }
                try writer.write(data)
                offset += Int64(data.count)
                state.bytesDone += Int64(data.count)
                progress(state)
            }
            guard offset == fresh.size else { throw changed(file.source.name) }
            try writer.finish(modificationTimeNanos: fresh.modificationTimeNanos)
            return FileFingerprint(name: name, size: fresh.size, modificationTimeNanos: fresh.modificationTimeNanos)
        } catch {
            writer.close()
            throw error
        }
    }

    private static func changed(_ name: String) -> ExportError {
        ExportError(description: "\(name) changed since the folder was opened. Open the folder again to export it.")
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
