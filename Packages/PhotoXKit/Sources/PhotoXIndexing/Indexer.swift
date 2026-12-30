import Foundation
import PhotoXFiles
import PhotoXMetadata
import PhotoXModel
import PhotoXSidecar

/// A photo's sidecar as indexing found it.
public enum SidecarState: Sendable, Equatable {
    /// No sidecar file.
    case none
    case fields(SidecarFields)
    /// There is a sidecar, but it can't be read or parsed: its real score is
    /// unknown, so the photo can't be rated over it.
    case unreadable(String)

    public var fields: SidecarFields? {
        switch self {
        case .none: .empty
        case .fields(let f): f
        case .unreadable: nil
        }
    }
}

/// One photo of the index.
public struct IndexedPhoto: Sendable, Equatable, Identifiable {
    public var photo: Photo
    public var metadata: PhotoMetadata?
    /// The camera's embedded JPEG thumbnail.
    public var thumbnail: Data?
    /// What a video clip is; nil for a photo.
    public var clip: ClipInfo?
    /// Embedded JPEGs of the main image file, smallest first.
    public var embeddedJPEGs: [Range<Int64>]
    public var sidecar: SidecarState
    /// Why some of the photo couldn't be read (shown on the tile).
    public var problem: String?
    /// The main image's size or header couldn't be read (an error, not a
    /// file without EXIF): the photo can't be told apart from another one
    /// with its name (`PhotoCheck.isKnown`).
    public var unidentified = false

    public var id: String { photo.id }

    /// What indexing found for the score.
    public var score: Score { sidecar.fields?.score ?? .none }
}

/// What indexing produces for one shoot: its photos with metadata and
/// scores. Rebuilt from the files; never the source of truth.
public struct ShootIndex: Sendable, Equatable {
    public var folder: URL
    public var photos: [IndexedPhoto]
    /// Visible files that aren't part of any photo or clip.
    public var otherFiles: Int
    /// The subfolders of `folder` ("": itself) that were listed for photos,
    /// where their sidecars are: also one that has no photos left.
    public var sidecarFolders: [String] = [""]
    /// Sidecar names, lowercased, of videos a folder has and doesn't show (a
    /// proxy), by that folder: changes to those aren't about missing photos.
    /// Not of one with a photo's name: that sidecar is the photo's.
    public var notShown: [String: Set<String>] = [:]
    /// Videos not shown because a photo beside them has their name: they'd
    /// share its sidecar.
    public var hiddenVideos = 0
    /// A camera card's shoot (`CardLayout`): what it's made of.
    public var card: CardContents?
    /// A folder opened with its subfolders (`FolderTree`): what it's made of.
    public var tree: TreeContents?

    /// Folders the shoot shows no photos of, though it covers them: a change
    /// waiting for one there isn't about a missing photo.
    public var withoutPhotos: [String] { card?.withoutPhotos ?? tree?.unreadable ?? [] }
    /// Those of them that couldn't be read.
    public var unreadable: [String] { card?.unreadable ?? tree?.unreadable ?? [] }

    public var rated: Int { photos.count { $0.score.rating != .unrated } }
    public var rejected: Int { photos.count { $0.score.isRejected } }
    public var unrated: Int { photos.count { $0.score.isUnrated } }
}

public struct IndexProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
    /// nil while estimating.
    public var secondsLeft: Double?

    public init(done: Int, total: Int, secondsLeft: Double? = nil) {
        (self.done, self.total, self.secondsLeft) = (done, total, secondsLeft)
    }
}

public enum IndexError: Error, Sendable, Equatable {
    /// The folder can't be listed.
    case cannotList(FileSystemError)
    /// The folder lists no photos or clips (twice). On a network share this is the
    /// "no file IDs" server setting more often than a really empty folder.
    case noPhotos
    /// A card without photos or clips.
    case noPhotosOnCard
    /// A phone's folders in `DCIM` (`100APPLE`): not a camera's card.
    case phonePhotos

    /// It looked like a card and isn't one with photos.
    var isNoCard: Bool {
        switch self {
        case .noPhotosOnCard, .phonePhotos: true
        case .cannotList, .noPhotos: false
        }
    }
}

/// Builds a `ShootIndex`: the only loader of per-photo metadata (CLAUDE.md
/// indexer rule). Per photo: one attribute lookup per file, one read of
/// the main image's first bytes (metadata and thumbnail), and the sidecar.
/// `inFlight` photos at a time.
public enum Indexer {
    /// Photos read at a time when opening a folder.
    public static let defaultInFlight = 4

    /// `dngIsRAW`: `.dng` files are RAWs (the demo shoot only; it has no
    /// videos). `willRead`: called with the subfolders the
    /// sidecars are in (`ShootIndex.sidecarFolders`; of a card, every
    /// camera folder) before any is read; an error from it ends the run.
    ///
    /// A folder's photos and video clips are one shoot (`ClipLayout`). One
    /// without any of its own that is a camera card (`CardLayout`) is one
    /// shoot of all its camera folders' photos and its clips. Where there
    /// are both they're in the order of their capture times (`CaptureOrder`).
    ///
    /// `ask`: looks for photos in subfolders too, and asks what to open when
    /// that isn't clear (`FolderQuestion`); nil: subfolders are left alone.
    /// `looking`: folders listed and photos found meanwhile, and how many of
    /// those are right in `folder`.
    public static func index(_ folder: URL, using fs: some FileSystem, inFlight: Int = defaultInFlight, dngIsRAW: Bool = false,
                             clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                             ask: (@Sendable (FolderQuestion) async -> FolderChoice)? = nil,
                             looking: @escaping @Sendable (Int, Int, Int) -> Void = { _, _, _ in },
                             willRead: @Sendable ([String]) async throws -> Void = { _ in },
                             progress: @escaping @Sendable (IndexProgress) -> Void = { _ in }) async throws -> ShootIndex {
        var top = FolderListing()
        let wantsFolders = ask != nil && !dngIsRAW
        for attempt in 0 ..< 2 {
            // Off Swift's pool too: on a dropped share the listing is the
            // first call to hang.
            let listed: Result<FolderListing, FileSystemError> = await BlockingIO.run {
                Result { () throws(FileSystemError) -> FolderListing in
                    wantsFolders ? try fs.listing(in: folder) : FolderListing(names: try fs.names(in: folder))
                }
            }
            do {
                top = try listed.get()
                top.names = top.names.filter(PhotoGrouping.isVisible)
            } catch {
                throw IndexError.cannotList(error)
            }
            // An empty first listing is a known iOS quirk: list once more.
            if !top.names.isEmpty || attempt == 1 { break }
        }
        let names = top.names
        var card: CardContents?, tree: TreeContents?
        var photos: [Photo], otherFiles: Int, hidden = 0
        if dngIsRAW {
            photos = PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, dngIsRAW: true)
            otherFiles = names.count - photos.reduce(0) { $0 + $1.files.count }
        } else {
            (photos, otherFiles, hidden) = ClipLayout.contents(of: "", names: names)
        }
        var sidecarFolders = [""]
        var notShown = ["": ClipLayout.sidecarNames(ofClipsIn: names, besides: photos)]
        do {
            var noCard: IndexError?, unread: FileSystemError?
            if photos.isEmpty, !dngIsRAW {
                do {
                    // Other folders beside only the camera's videos: all
                    // of it is wanted, not just those.
                    let others = wantsFolders && top.folders.contains { !FolderTree.isSkipped($0) && !cameraNames.contains($0.lowercased()) }
                    if let found = try await cardPhotos(in: folder, names: names, others: others, using: fs, willRead: willRead) {
                        (photos, otherFiles, hidden, notShown) = (found.photos, found.otherFiles, found.hidden, found.notShown)
                        sidecarFolders = found.card.folders + [found.card.videos].compactMap(\.self)
                        // Only videos: a folder like any other.
                        card = found.card.folders.isEmpty && found.card.withoutPhotos.isEmpty ? nil : found.card
                    }
                } catch let error as IndexError where wantsFolders && error.isNoCard {
                    noCard = error   // a phone's, or nothing in its folders: maybe photos elsewhere
                }
            }
            if card == nil, sidecarFolders == [""], let ask, wantsFolders, !top.folders.allSatisfy(FolderTree.isSkipped) {
                let found = try await FolderTree.find(in: folder, top: top, using: fs, progress: looking)
                unread = found.failure
                var choice = found.deeper > 0 ? FolderChoice.withSubfolders : .thisFolder
                if let question = FolderQuestion(found) { choice = await ask(question) }
                try Task.checkCancellation()
                switch choice {
                case .cancel: throw CancellationError()
                case .thisFolder: break
                case .withSubfolders:
                    let all = try await treePhotos(found, in: folder, using: fs, willRead: willRead)
                    (photos, otherFiles, hidden, notShown, tree) = (all.photos, all.otherFiles, all.hidden, all.notShown, all.tree)
                    sidecarFolders = all.tree.folders
                }
            }
            if photos.isEmpty, let noCard { throw noCard }
            if photos.isEmpty, let unread { throw IndexError.cannotList(unread) }
        }
        guard !photos.isEmpty else { throw IndexError.noPhotos }
        if sidecarFolders == [""], tree == nil { try await willRead(sidecarFolders) }

        var estimator = TimeLeftEstimator(total: photos.count, start: clock())
        progress(IndexProgress(done: 0, total: photos.count, secondsLeft: nil))
        var results = [IndexedPhoto?](repeating: nil, count: photos.count)
        try await withThrowingTaskGroup(of: (Int, IndexedPhoto).self) { group in
            var next = 0
            func add() {
                let i = next
                let photo = photos[i]
                // On Dispatch threads: a read stuck on a dropped share must not
                // hold Swift's pool (the sidecar write queue runs there).
                group.addTask { (i, await BlockingIO.run { photo.clip == nil ? indexPhoto(photo, in: folder, using: fs) : indexClip(photo, in: folder, using: fs) }) }
                next += 1
            }
            while next < min(inFlight, photos.count) { add() }
            var done = 0
            while let (i, indexed) = try await group.next() {
                try Task.checkCancellation()
                results[i] = indexed
                done += 1
                progress(IndexProgress(done: done, total: photos.count, secondsLeft: estimator.record(done: done, at: clock())))
                if next < photos.count { add() }
            }
        }
        var index = ShootIndex(folder: folder, photos: results.compactMap { $0 }, otherFiles: otherFiles, sidecarFolders: sidecarFolders,
                               notShown: notShown, hiddenVideos: hidden, card: card, tree: tree)
        // By capture time where there are photos and clips: a card's all
        // together, any other folder's within it.
        if card == nil, index.photos.contains(where: { $0.photo.clip != nil }) {
            var byTime: [IndexedPhoto] = []
            for run in index.photos.chunked(by: { FolderGroup.card(of: $0.photo.folder) == FolderGroup.card(of: $1.photo.folder) }) {
                byTime += CaptureOrder.sorted(run)
            }
            index.photos = byTime
        }
        return index.ordered(byFolder: false)
    }

    /// The photos of the folders `found`, folder by folder. They're listed
    /// again after `willRead`: what's settled is forgotten there, and a
    /// sidecar saved since the first listing has to be seen. Those that
    /// couldn't be listed aren't tried again: what's inside them wouldn't be
    /// found now.
    private static func treePhotos(_ found: FolderTree, in folder: URL, using fs: some FileSystem,
                                   willRead: ([String]) async throws -> Void) async throws
        -> (photos: [Photo], otherFiles: Int, hidden: Int, notShown: [String: Set<String>], tree: TreeContents) {
        try await willRead((found.folders + found.unreadable).sorted(by: FolderTree.before))
        let listed = await listAll(found.folders + found.folders.flatMap { found.sides[$0] ?? [] }, in: folder, using: fs)
        try Task.checkCancellation()
        var tree = TreeContents(), photos: [Photo] = [], otherFiles = 0, hidden = 0, notShown: [String: Set<String>] = [:], failure: FileSystemError?
        for path in found.folders {
            switch listed[path] {
            case .success(let names)?:
                let (its, others, same) = ClipLayout.contents(of: path, names: names, sides: sideListings(found.sides[path] ?? [], listed))
                guard !its.isEmpty else {
                    // It had photos a moment ago: not to be called empty.
                    tree.unreadable.append(path)
                    continue
                }
                tree.folders.append(path)
                photos += its
                otherFiles += others
                hidden += same
                notShown[path] = ClipLayout.sidecarNames(ofClipsIn: names, besides: its)
            case .failure(let error)?:
                tree.unreadable.append(path)
                failure = failure ?? error
            case nil: continue
            }
        }
        if photos.isEmpty, let failure { throw IndexError.cannotList(failure) }
        tree.unreadable = (tree.unreadable + found.unreadable).sorted(by: FolderTree.before)
        tree.notFollowed = found.notFollowed
        tree.otherVolumes = found.otherVolumes
        return (photos, otherFiles, hidden, notShown, tree)
    }

    /// The visible names in each of `folders`, a few listings at a time.
    private static func listAll(_ folders: [String], in root: URL, using fs: some FileSystem) async -> [String: Result<[String], FileSystemError>] {
        var listed: [String: Result<[String], FileSystemError>] = [:]
        await withTaskGroup(of: (String, Result<[String], FileSystemError>).self) { group in
            var left = folders[...]
            func add() {
                guard let path = left.popFirst() else { return }
                group.addTask {
                    (path, await BlockingIO.run {
                        do throws(FileSystemError) { return .success(try CardLayout.list(path, in: root, using: fs)) } catch { return .failure(error) }
                    })
                }
            }
            for _ in 0 ..< foldersAtOnce { add() }
            while let (path, result) = await group.next() {
                listed[path] = result
                add()
            }
        }
        return listed
    }

    /// The folders a camera makes at the top of a card, or in `M4ROOT`.
    private static let cameraNames = FolderTree.besideClips.union(["dcim", "private", "m4root", "clip", "avf_info"])

    /// Camera folders listed at a time.
    private static let foldersAtOnce = 4

    /// The photos and clips of the card `folder` is (`names`: its listing),
    /// folder by folder; nil when it isn't one. `others`: it has folders
    /// that aren't a camera's, so with no `DCIM` it isn't one. Throws when it
    /// is one and has none.
    private static func cardPhotos(in folder: URL, names: [String], others: Bool, using fs: some FileSystem,
                                   willRead: ([String]) async throws -> Void) async throws
        -> (photos: [Photo], otherFiles: Int, hidden: Int, notShown: [String: Set<String>], card: CardContents)? {
        let found = await BlockingIO.run { () -> (Result<CardLayout?, FileSystemError>, ClipLayout.Place?) in
            let place = ClipLayout.place(in: folder, names: names, using: fs)
            do throws(FileSystemError) { return (.success(try CardLayout.find(in: folder, names: names, using: fs)), place) } catch { return (.failure(error), place) }
        }
        let layout = try found.0.mapError({ IndexError.cannotList($0) }).get(), place = found.1
        guard layout != nil || place != nil && !others else { return nil }
        let cameraFolders = layout?.folders ?? []
        // Before any is listed: what's settled is forgotten in `willRead`,
        // and a sidecar saved after that has to be in the listing.
        try await willRead(cameraFolders + [place?.clips].compactMap(\.self))
        let listed = await listAll(cameraFolders + (place.map { [$0.clips] + $0.sides } ?? []), in: folder, using: fs)
        try Task.checkCancellation()
        var card = CardContents(), photos: [Photo] = [], otherFiles = 0, hidden = 0, notShown: [String: Set<String>] = [:], failure: FileSystemError?
        for path in cameraFolders + [place?.clips].compactMap(\.self) {
            let forClips = path == place?.clips
            switch listed[path] {
            case .success(let names)?:
                // Each by itself: a RAW never pairs with another folder's HIF.
                let sides = forClips ? sideListings(place?.sides ?? [], listed) : []
                let its = ClipLayout.contents(of: path, names: names, sides: sides)
                // Without a video in it: a card that has none (now: what
                // waits there is kept), or someone's own folder called Clip.
                if forClips, !its.photos.contains(where: { $0.clip != nil }) {
                    if layout != nil, its.photos.isEmpty { card.empty.append(path) }
                    continue
                }
                guard !its.photos.isEmpty else {
                    card.empty.append(path)
                    continue
                }
                if forClips { card.videos = path } else { card.folders.append(path) }
                photos += its.photos
                otherFiles += its.others
                hidden += its.hidden
                notShown[path] = ClipLayout.sidecarNames(ofClipsIn: names, besides: its.photos)
            case .failure(let error)? where error.code == ENOTDIR || error.code == ENOENT && forClips:
                continue   // a file with a camera folder's name
            case .failure(let error)?:
                card.unreadable.append(path)
                failure = failure ?? error
            case nil:
                continue
            }
        }
        if photos.isEmpty, let failure { throw IndexError.cannotList(failure) }
        if photos.isEmpty, layout == nil { return nil }
        card.isDCIM = layout?.isDCIM ?? false
        card.otherFolders = layout?.otherFolders ?? 0
        card.loosePhotos = layout?.loosePhotos ?? 0
        if photos.isEmpty { throw IndexError.noPhotosOnCard }
        if !card.folders.isEmpty, card.folders.allSatisfy(CardLayout.isPhoneFolder) { throw IndexError.phonePhotos }
        return (photos, otherFiles, hidden, notShown, card)
    }

    /// The listings of `folders`, those that could be listed: without them
    /// clips are shown all the same, with no proxy or thumbnail.
    private static func sideListings(_ folders: [String], _ listed: [String: Result<[String], FileSystemError>]) -> [ClipLayout.Listing] {
        folders.compactMap { folder in
            guard case .success(let names)? = listed[folder] else { return nil }
            return ClipLayout.Listing(folder: folder, names: names)
        }
    }

    /// One photo: fingerprints, header, sidecar. Never throws: what can't be
    /// read is reported on the photo.
    static func indexPhoto(_ photo: Photo, in folder: URL, using fs: some FileSystem) -> IndexedPhoto {
        var photo = photo
        var problems: [String] = []
        // Files whose size couldn’t be looked up.
        var noSize: Set<String> = []
        func lookUp(_ file: PhotoFile?) -> PhotoFile? {
            guard var file else { return nil }
            do {
                file.fingerprint = try fs.fingerprint(of: file.url(in: folder))
            } catch {
                problems.append("\(error)")
                noSize.insert(file.name)
            }
            return file
        }
        // The header is read first (it needs only names), then every file is
        // looked up: a read that downloads files (a cloud-backed folder) may
        // give them new modification times, and sidecar writes check the
        // photo's RAW, else its HIF/JPG, against what's found here.
        var header: PhotoHeader?
        var headerFailed = false
        if let main = photo.mainImage {
            do {
                header = try MetadataReader.header(main.url(in: folder), using: fs)
            } catch {
                problems.append("\(error)")
                headerFailed = true
            }
        }
        photo.raw = lookUp(photo.raw)
        photo.compressed = lookUp(photo.compressed)
        photo.sidecar = lookUp(photo.sidecar)
        photo.voiceMemo = lookUp(photo.voiceMemo)
        // Ignored copies: only their size, for the folder info. Not part of
        // the photo, so a failed lookup (size 0) isn't its problem.
        for i in photo.ignored.indices {
            if let fingerprint = try? fs.fingerprint(of: photo.ignored[i].url(in: folder)) {
                photo.ignored[i].fingerprint = fingerprint
            }
        }

        return IndexedPhoto(photo: photo, metadata: header?.metadata, thumbnail: header?.thumbnail,
                            embeddedJPEGs: header?.embeddedJPEGs ?? [], sidecar: readSidecar(of: photo, in: folder, using: fs),
                            problem: problems.isEmpty ? nil : problems.joined(separator: "; "),
                            // What identifies it: the RAW's size (else the HIF/JPG's) and the header's capture time.
                            unidentified: headerFailed || photo.mainFile.map { noSize.contains($0.name) } ?? false)
    }
}

extension Indexer {
    /// Read where it's written (`Photo.sidecarURL`), never elsewhere.
    static func readSidecar(of photo: Photo, in folder: URL, using fs: some FileSystem) -> SidecarState {
        guard photo.sidecar != nil else { return .none }
        do {
            let data = try fs.read(photo.sidecarURL(in: folder), offset: 0, length: 16 * 1024 * 1024 + 1)
            return .fields(try SidecarEditor.read(data))
        } catch let refusal as SidecarEditor.Refusal {
            return .unreadable(refusal.description)
        } catch {
            return .unreadable("\(error)")
        }
    }

    /// The camera's clip thumbnails keep their header and small JPEG within this.
    static let clipThumbnailPrefix = 16 * 1024

    /// One clip: its files, what its MP4 says about it, the camera's
    /// thumbnail, and its sidecar. A few small reads, never the video.
    /// A proxy or thumbnail whose content says it's another clip's (two
    /// cards' files merged into one folder) isn't used. Never throws, as
    /// `indexPhoto`.
    static func indexClip(_ photo: Photo, in folder: URL, using fs: some FileSystem) -> IndexedPhoto {
        guard var clip = photo.clip else { return indexPhoto(photo, in: folder, using: fs) }
        var problems: [String] = [], ignored = photo.ignored
        var unidentified = false
        /// `file` with its size and time; nil when they can't be looked up.
        func lookUp(_ file: PhotoFile?) -> PhotoFile? {
            guard var file, let found = try? fs.fingerprint(of: file.url(in: folder)) else { return nil }
            file.fingerprint = found
            return file
        }
        func drop(_ slot: WritableKeyPath<Clip, PhotoFile?>) {
            if let file = clip[keyPath: slot] { ignored.append(file) }
            clip[keyPath: slot] = nil
        }

        var header: ClipHeader?
        do {
            let size = try fs.fingerprint(of: clip.main.url(in: folder)).size
            header = try ClipReader.header(clip.main.url(in: folder), size: size, info: clip.info?.url(in: folder), using: fs)
            if header == nil { problems.append("not a video PhotoX can read") }
        } catch {
            problems.append("\(error)")
        }
        // Looked up after the read: a read that downloads the file (a
        // cloud-backed folder) may give it a new modification time.
        if let main = lookUp(clip.main) { clip.main = main } else { unidentified = true }
        if header == nil { unidentified = true }

        if let proxy = clip.proxy {
            // Same recording, or it isn't used: another clip's proxy must
            // never play while this one is rated.
            if let found = lookUp(proxy), let mine = header?.info.clipID,
               (try? ClipReader.clipID(found.url(in: folder), size: found.fingerprint.size, using: fs)) == mine {
                clip.proxy = found
            } else {
                drop(\.proxy)
            }
        }
        var thumbnail: Data?
        if let file = clip.thumbnail {
            let picture = try? MetadataReader.header(file.url(in: folder), using: fs, prefixLength: clipThumbnailPrefix)
            if let mine = header?.metadata.captureTime, picture?.metadata.captureTime?.isSameSecond(as: mine) != true {
                drop(\.thumbnail)
            } else {
                thumbnail = picture?.thumbnail
                clip.thumbnail = lookUp(file) ?? file
            }
        }
        clip.info = lookUp(clip.info) ?? clip.info
        ignored = ignored.map { lookUp($0) ?? $0 }
        let sidecar = photo.sidecar.map { lookUp($0) ?? $0 }
        let indexed = Photo(stem: photo.stem, sidecar: sidecar, ignored: ignored, clip: clip)
        return IndexedPhoto(photo: indexed, metadata: header?.metadata, thumbnail: thumbnail, clip: header?.info, embeddedJPEGs: [],
                            sidecar: readSidecar(of: indexed, in: folder, using: fs),
                            problem: problems.isEmpty ? nil : problems.joined(separator: "; "), unidentified: unidentified)
    }
}

/// Time left from the rate over the last ~2 seconds; nil ("Estimating…")
/// during the first second.
public struct TimeLeftEstimator: Sendable {
    public let total: Int
    public let start: Double
    private var samples: [(time: Double, done: Int)] = []

    public init(total: Int, start: Double) {
        self.total = total
        self.start = start
        samples = [(start, 0)]
    }

    public mutating func record(done: Int, at time: Double) -> Double? {
        samples.append((time, done))
        while samples.count > 2, time - samples[0].time > 2 { samples.removeFirst() }
        guard time - start >= 1, let first = samples.first, time > first.time, done > first.done else { return nil }
        let rate = Double(done - first.done) / (time - first.time)
        return Double(total - done) / rate
    }
}

private extension Array {
    /// Runs of neighbours that belong together.
    func chunked(by together: (Element, Element) -> Bool) -> [[Element]] {
        var runs: [[Element]] = []
        for element in self {
            if let last = runs.last?.last, together(last, element) { runs[runs.count - 1].append(element) } else { runs.append([element]) }
        }
        return runs
    }
}
