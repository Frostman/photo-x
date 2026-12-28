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
    /// Sidecar names, lowercased, of the video clips a folder opened for its photos has
    /// and doesn't show: changes to those aren't about missing photos.
    public var notShown: Set<String> = []

    public var rated: Int { photos.count { $0.score.rating != .unrated } }
    public var rejected: Int { photos.count { $0.score.isRejected } }
    public var unrated: Int { photos.count { $0.score.isUnrated } }
}

public struct IndexProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
    /// nil while estimating.
    public var secondsLeft: Double?
}

public enum IndexError: Error, Sendable, Equatable {
    /// The folder can't be listed.
    case cannotList(FileSystemError)
    /// The folder lists no photos (twice). On a network share this is the
    /// "no file IDs" server setting more often than a really empty folder.
    case noPhotos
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
    /// sidecars are in (`ShootIndex.sidecarFolders`) before any is read;
    /// an error from it ends the run.
    public static func index(_ folder: URL, using fs: some FileSystem, inFlight: Int = defaultInFlight, dngIsRAW: Bool = false, clips: Bool = false,
                             clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                             willRead: @Sendable ([String]) async throws -> Void = { _ in },
                             progress: @escaping @Sendable (IndexProgress) -> Void = { _ in }) async throws -> ShootIndex {
        var names: [String] = []
        for attempt in 0 ..< 2 {
            // Off Swift's pool too: on a dropped share the listing is the
            // first call to hang.
            let listed: Result<[String], FileSystemError> = await BlockingIO.run {
                Result { () throws(FileSystemError) -> [String] in try fs.names(in: folder) }
            }
            do {
                names = try listed.get().filter(PhotoGrouping.isVisible)
            } catch {
                throw IndexError.cannotList(error)
            }
            // An empty first listing is a known iOS quirk: list once more.
            if !names.isEmpty || attempt == 1 { break }
        }
        let photos: [Photo], otherFiles: Int, sidecarFolders: [String], notShown: Set<String>
        if clips {
            let top = names
            let layout = await BlockingIO.run { try? ClipLayout.find(in: folder, names: top, using: fs) }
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
            notShown = []
        } else {
            photos = PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, dngIsRAW: dngIsRAW)
            otherFiles = names.count - photos.reduce(0) { $0 + $1.files.count }
            sidecarFolders = [""]
            notShown = ClipLayout.sidecarNames(ofClipsIn: names, besides: photos)
        }
        guard !photos.isEmpty else { throw IndexError.noPhotos }
        if !clips { try await willRead(sidecarFolders) }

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
                          notShown: notShown)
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
