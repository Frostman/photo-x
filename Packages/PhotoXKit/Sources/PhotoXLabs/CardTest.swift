import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import PhotoXSidecar

/// Labs' card test (Dangerous): changes the star rating of a few photos
/// that already have a sidecar, over and over, through the app's own write
/// queue, so the card can be pulled mid-write, replugged, swapped or the
/// share dropped. Restore puts each rating back. Only `<stem>.xmp` files are
/// written (CLAUDE.md invariant 5), and only ones that exist already (each
/// change is pinned to the photo and requires its sidecar), so nothing new
/// is left on the card.
public enum CardTest {
    /// Photos changed per test.
    public static let photoCount = 5
    /// Time between changes.
    public static let interval: Duration = .milliseconds(250)

    /// The photos a test may change: those with a sidecar the indexer could
    /// read, and that can be told apart from another photo with their name
    /// (not `unidentified`), spread through the shoot.
    public static func candidates(_ photos: [IndexedPhoto]) -> [IndexedPhoto] {
        Benchmark.spread(photos.filter {
            guard !$0.unidentified, case .fields = $0.sidecar else { return false }
            return true
        }, count: photoCount)
    }

    /// The rating set in round `round` (1★ to 5★ in turn), so each photo's
    /// next value differs from its last.
    public static func rating(round: Int) -> Rating {
        Rating(round % 5 + 1)!
    }
}

/// What a card test changed and how to put it back. Saved on the device
/// (never on the card) before the first change, so a test cut short by a
/// pulled card or a killed app can still be restored. Until it is, the
/// app doesn't let anyone rate its photos, so Restore can put every
/// original back without guessing which values came from the test.
public struct CardTestRecord: Codable, Sendable, Equatable {
    /// One test photo, by sidecar name.
    public struct Entry: Codable, Sendable, Equatable {
        /// `xmp:Rating` before the test (nil: the sidecar had none).
        public var original: String?
        /// Which photo it is (capture time, main file size): a folder of the
        /// same name elsewhere, or a reused file name, isn't touched.
        public var photo: PhotoCheck

        public init(original: String?, photo: PhotoCheck) {
            self.original = original
            self.photo = photo
        }
    }

    public var started: Date
    /// The tested folder's name and its parent's: a replugged card can come
    /// back under another mount path, but these stay; a same-named folder
    /// elsewhere on a share usually has another parent.
    public var folderName: String
    public var parentName: String
    public var volume: VolumeIdentity
    public var entries: [String: Entry]

    public init(started: Date, folder: URL, volume: VolumeIdentity, entries: [String: Entry]) {
        self.started = started
        folderName = folder.lastPathComponent
        parentName = folder.deletingLastPathComponent().lastPathComponent
        self.volume = volume
        self.entries = entries
    }

    /// Whether `folder` on `volume` is the one tested. Each photo is checked
    /// too (`holds`).
    public func matches(folder: URL, volume: VolumeIdentity?) -> Bool {
        folderName == folder.lastPathComponent && parentName == folder.deletingLastPathComponent().lastPathComponent
            && self.volume == volume
    }

    /// Whether the photo `sidecarName`, identified by `photo`, is one of the
    /// test's photos, or may be (it can't be told apart: `PhotoCheck.sameAs`).
    public func holds(sidecarName: String, photo: PhotoCheck) -> Bool {
        guard let entry = entries[sidecarName] else { return false }
        return entry.photo.sameAs(photo) != false
    }
}

/// The saved `CardTestRecord`, in the app's own storage.
public final class CardTestStore: @unchecked Sendable {
    public struct Failure: Error, Sendable, CustomStringConvertible {
        public let description: String
    }

    private let url: URL?
    private var memory: CardTestRecord?

    /// `url` nil keeps the record in memory (tests).
    public init(url: URL?) {
        self.url = url
    }

    /// The saved record; nil when there is none or it can't be read (see
    /// `unreadable`).
    public func load() -> CardTestRecord? {
        guard let url else { return memory }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CardTestRecord.self, from: data)
    }

    /// A record file is there but can't be read or isn't a record.
    public var unreadable: Bool {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return false }
        return load() == nil
    }

    /// Writes the record and flushes it to storage before returning.
    public func save(_ record: CardTestRecord) throws(Failure) {
        guard let url else { memory = record; return }
        do {
            let data = try JSONEncoder().encode(record)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temp = url.deletingLastPathComponent().appending(path: "." + url.lastPathComponent + ".next")
            try data.write(to: temp)
            let handle = try FileHandle(forUpdating: temp)
            try handle.synchronize()
            try handle.close()
            guard rename(temp.path, url.path) == 0 else {
                throw Failure(description: String(cString: strerror(errno)))
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(description: "\(error)")
        }
    }

    /// Removes the record. Throws if it's still there afterwards.
    public func clear() throws(Failure) {
        memory = nil
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw Failure(description: "\(error)")
        }
    }
}
