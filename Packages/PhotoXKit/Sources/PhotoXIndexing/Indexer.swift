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

    /// `dngIsRAW`: `.dng` files are RAWs (the demo shoot only).
    public static func index(_ folder: URL, using fs: some FileSystem, inFlight: Int = defaultInFlight, dngIsRAW: Bool = false,
                             clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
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
        let photos = PhotoGrouping.photos(from: names.map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }, dngIsRAW: dngIsRAW)
        guard !photos.isEmpty else { throw IndexError.noPhotos }
        let inPhotos = photos.reduce(0) { $0 + files(of: $1).count }
        let otherFiles = names.count - inPhotos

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
                group.addTask { (i, await BlockingIO.run { indexPhoto(photo, in: folder, using: fs) }) }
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
        return ShootIndex(folder: folder, photos: results.compactMap { $0 }, otherFiles: otherFiles)
    }

    private static func files(of photo: Photo) -> [PhotoFile] {
        [photo.raw, photo.compressed, photo.sidecar, photo.voiceMemo].compactMap { $0 } + photo.ignored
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
                file.fingerprint = try fs.fingerprint(of: folder.appending(path: file.name))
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
                header = try MetadataReader.header(folder.appending(path: main.name), using: fs)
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
            if let fingerprint = try? fs.fingerprint(of: folder.appending(path: photo.ignored[i].name)) {
                photo.ignored[i].fingerprint = fingerprint
            }
        }

        var sidecar = SidecarState.none
        if let file = photo.sidecar {
            do {
                let data = try fs.read(folder.appending(path: file.name), offset: 0, length: 16 * 1024 * 1024 + 1)
                sidecar = .fields(try SidecarEditor.read(data))
            } catch let refusal as SidecarEditor.Refusal {
                sidecar = .unreadable(refusal.description)
            } catch {
                sidecar = .unreadable("\(error)")
            }
        }
        return IndexedPhoto(photo: photo, metadata: header?.metadata, thumbnail: header?.thumbnail,
                            embeddedJPEGs: header?.embeddedJPEGs ?? [], sidecar: sidecar,
                            problem: problems.isEmpty ? nil : problems.joined(separator: "; "),
                            // What identifies it: the RAW's size (else the HIF/JPG's) and the header's capture time.
                            unidentified: headerFailed || (photo.raw ?? photo.compressed).map { noSize.contains($0.name) } ?? false)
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
