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
    /// Visible files that aren't part of any photo (videos, other files).
    public var otherFiles: Int
    /// The subfolders of `folder` ("": itself) that were listed for photos,
    /// where their sidecars are: also one that has no photos left.
    public var sidecarFolders: [String] = [""]
    /// Sidecar names, lowercased, of the video clips a folder opened for its
    /// photos has and doesn't show, by that folder: changes to those aren't
    /// about missing photos.
    public var notShown: [String: Set<String>] = [:]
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
    /// The folder lists no photos (twice). On a network share this is the
    /// "no file IDs" server setting more often than a really empty folder.
    case noPhotos
    /// A card without photos: how many video clips it has.
    case noPhotosOnCard(videos: Int)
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

    /// `dngIsRAW`: `.dng` files are RAWs (the demo shoot only). `clips`:
    /// the folder is opened for its video clips (`ClipLayout`); otherwise
    /// videos are other files. `willRead`: called with the subfolders the
    /// sidecars are in (`ShootIndex.sidecarFolders`; of a card, every
    /// camera folder) before any is read; an error from it ends the run.
    ///
    /// A folder without photos of its own that is a camera card (`CardLayout`)
    /// is one shoot of all its camera folders' photos.
    ///
    /// `ask`: looks for photos in subfolders too, and asks what to open when
    /// that isn't clear (`FolderQuestion`); nil: subfolders are left alone.
    /// `looking`: folders listed and photos found meanwhile, and how many of
    /// those are right in `folder`.
    public static func index(_ folder: URL, using fs: some FileSystem, inFlight: Int = defaultInFlight, dngIsRAW: Bool = false, clips: Bool = false,
                             clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                             ask: (@Sendable (FolderQuestion) async -> FolderChoice)? = nil,
                             looking: @escaping @Sendable (Int, Int, Int) -> Void = { _, _, _ in },
                             willRead: @Sendable ([String]) async throws -> Void = { _ in },
                             progress: @escaping @Sendable (IndexProgress) -> Void = { _ in }) async throws -> ShootIndex {
        var top = FolderListing()
        let wantsFolders = ask != nil && !clips && !dngIsRAW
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
        var photos: [Photo], otherFiles: Int, sidecarFolders: [String], notShown: [String: Set<String>]
        var card: CardContents?, tree: TreeContents?
        if clips {
            let layout = await BlockingIO.run { try? ClipLayout.find(in: folder, names: names, using: fs) }
            guard var layout else { throw IndexError.noPhotos }
            sidecarFolders = [layout.clips.folder]
            try await willRead(sidecarFolders)
            if !layout.clips.folder.isEmpty {
                // A sidecar saved since it was listed counts too: what's
                // settled is forgotten only now (`willRead`).
                let found = layout
                layout = await BlockingIO.run { found.listedAgain(in: folder, using: fs) }
            }
            (photos, otherFiles) = layout.photos()
            notShown = [:]
        } else {
            photos = PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, dngIsRAW: dngIsRAW)
            otherFiles = names.count - photos.reduce(0) { $0 + $1.files.count }
            sidecarFolders = [""]
            notShown = ["": ClipLayout.sidecarNames(ofClipsIn: names, besides: photos)]
            var noCard: IndexError?, unread: FileSystemError?
            if photos.isEmpty, !dngIsRAW {
                do {
                    if let found = try await cardPhotos(in: folder, names: names, using: fs, willRead: willRead) {
                        (photos, otherFiles, notShown) = (found.photos, found.otherFiles, found.notShown)
                        sidecarFolders = found.card.folders
                        card = found.card
                    }
                } catch let error as IndexError where wantsFolders && error.isNoCard {
                    noCard = error   // a phone's, or nothing in its folders: maybe photos elsewhere
                }
            }
            if card == nil, let ask, wantsFolders, !top.folders.allSatisfy(FolderTree.isSkipped) {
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
                    (photos, otherFiles, notShown, tree) = (all.photos, all.otherFiles, all.notShown, all.tree)
                    sidecarFolders = all.tree.folders
                }
            }
            if photos.isEmpty, let noCard { throw noCard }
            if photos.isEmpty, let unread { throw IndexError.cannotList(unread) }
        }
        guard !photos.isEmpty else { throw IndexError.noPhotos }
        if !clips, card == nil, tree == nil { try await willRead(sidecarFolders) }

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
        return ShootIndex(folder: folder, photos: results.compactMap { $0 }, otherFiles: otherFiles, sidecarFolders: sidecarFolders,
                          notShown: notShown, card: card, tree: tree)
    }

    /// The photos of the folders `found`, folder by folder. They're listed
    /// again after `willRead`: what's settled is forgotten there, and a
    /// sidecar saved since the first listing has to be seen. Those that
    /// couldn't be listed aren't tried again: what's inside them wouldn't be
    /// found now.
    private static func treePhotos(_ found: FolderTree, in folder: URL, using fs: some FileSystem,
                                   willRead: ([String]) async throws -> Void) async throws
        -> (photos: [Photo], otherFiles: Int, notShown: [String: Set<String>], tree: TreeContents) {
        try await willRead((found.folders + found.unreadable).sorted(by: FolderTree.before))
        let listed = await listAll(found.folders, in: folder, using: fs)
        try Task.checkCancellation()
        var tree = TreeContents(), photos: [Photo] = [], otherFiles = 0, notShown: [String: Set<String>] = [:], failure: FileSystemError?
        for path in found.folders {
            switch listed[path] {
            case .success(let names)?:
                let its = FolderTree.photos(in: names, folder: path)
                guard !its.isEmpty else {
                    // It had photos a moment ago: not to be called empty.
                    tree.unreadable.append(path)
                    continue
                }
                tree.folders.append(path)
                photos += its
                otherFiles += names.count - its.reduce(0) { $0 + $1.files.count }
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
        return (photos, otherFiles, notShown, tree)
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

    /// Camera folders listed at a time.
    private static let foldersAtOnce = 4

    /// The photos of the card `folder` is (`names`: its listing), folder by
    /// folder; nil when it isn't one. Throws when it is one and has none.
    private static func cardPhotos(in folder: URL, names: [String], using fs: some FileSystem,
                                   willRead: ([String]) async throws -> Void) async throws
        -> (photos: [Photo], otherFiles: Int, notShown: [String: Set<String>], card: CardContents)? {
        let found = await BlockingIO.run { () -> Result<CardLayout?, FileSystemError> in
            do throws(FileSystemError) { return .success(try CardLayout.find(in: folder, names: names, using: fs)) } catch { return .failure(error) }
        }
        guard let layout = try found.mapError({ IndexError.cannotList($0) }).get() else {
            // Only the card's videos (or `M4ROOT` itself): said so.
            let videos = await BlockingIO.run { ClipLayout.count(in: folder, names: names, using: fs) }
            if videos > 0 { throw IndexError.noPhotosOnCard(videos: videos) }
            return nil
        }
        // Before any is listed: what's settled is forgotten in `willRead`,
        // and a sidecar saved after that has to be in the listing.
        try await willRead(layout.folders)
        let listed = await listAll(layout.folders, in: folder, using: fs)
        try Task.checkCancellation()
        var card = CardContents(), photos: [Photo] = [], otherFiles = 0, notShown: [String: Set<String>] = [:], failure: FileSystemError?
        for path in layout.folders {
            switch listed[path] {
            case .success(let names)?:
                // Each by itself: a RAW never pairs with another folder's HIF.
                let found = PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, folder: path)
                guard !found.isEmpty else {
                    card.empty.append(path)
                    continue
                }
                card.folders.append(path)
                photos += found
                otherFiles += names.count - found.reduce(0) { $0 + $1.files.count }
                notShown[path] = ClipLayout.sidecarNames(ofClipsIn: names, besides: found)
            case .failure(let error)? where error.code == ENOTDIR:
                continue   // a file with a camera folder's name
            case .failure(let error)?:
                card.unreadable.append(path)
                failure = failure ?? error
            case nil:
                continue
            }
        }
        if photos.isEmpty, let failure { throw IndexError.cannotList(failure) }
        card.isDCIM = layout.isDCIM
        card.otherFolders = layout.otherFolders
        card.loosePhotos = layout.loosePhotos
        card.videos = await BlockingIO.run { ClipLayout.count(in: folder, names: names, using: fs) }
        if photos.isEmpty { throw IndexError.noPhotosOnCard(videos: card.videos) }
        if card.folders.allSatisfy(CardLayout.isPhoneFolder) { throw IndexError.phonePhotos }
        return (photos, otherFiles, notShown, card)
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
