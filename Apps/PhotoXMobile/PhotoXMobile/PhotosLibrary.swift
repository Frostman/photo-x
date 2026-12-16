import Foundation
import Photos
import PhotoXExport
import Synchronization
import UIKit
import UniformTypeIdentifiers

/// A user album photos can be added to.
struct PhotosAlbum: Identifiable, Hashable, Sendable {
    /// The collection's local identifier.
    var id: String
    var title: String
    /// Folders it's in, outermost first ("Travel").
    var folders: [String] = []
    var count: Int = 0

    /// "Travel › Tahoe".
    var path: String { (folders + [title]).joined(separator: " › ") }
}

/// What export needs from Photos besides adding: access, the album list,
/// a new album, and what's in an album already. PhotoKit in the app; a
/// fake in UI tests.
protocol PhotosAlbums: Sendable {
    /// Asks once for add-only access (library only) or full access
    /// (albums); true when granted. Full access means `.authorized`, not
    /// limited: limited access can't list albums.
    func requestAccess(full: Bool) async -> Bool
    /// What full access is now, without asking.
    func fullAccess() -> PHAuthorizationStatus
    /// Every user album photos can be added to, folders walked.
    func albums() async -> [PhotosAlbum]
    func create(_ title: String) async throws -> PhotosAlbum
    /// The album, if it's still there and can take photos.
    func album(_ id: String) async -> PhotosAlbum?
    /// Keys of `items` already in the album: a photo there with the same
    /// file name and a creation time within a second of the capture time.
    func alreadyIn(_ album: String, _ items: [PhotosItem]) async -> Set<String>
    /// A small picture of the album's key photo.
    func thumbnail(_ album: String, side: CGFloat) async -> UIImage?
}

/// The Photos library through PhotoKit. One photo per change, from its
/// bytes (the file stays where it is; only its contents are handed over).
struct PhotoKitLibrary: PhotosLibrary, PhotosAlbums {
    struct AlbumGone: LocalizedError {
        var errorDescription: String? { "The album isn’t there any more, or can’t take photos." }
    }

    struct NotCreated: LocalizedError {
        var errorDescription: String? { "Photos didn’t create it." }
    }

    func add(_ data: Data, name: String, stars: Int, keywords: [String], withScore: Bool, album: String?) async throws -> String {
        var collection: PHAssetCollection?
        if let album {
            collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject
            guard let collection, collection.canPerform(.addContent) else { throw AlbumGone() }
        }
        let created = Mutex<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.contentType = Self.contentType(name)
            request.addResource(with: .photo, data: data, options: options)
            if withScore {
                if let rating = PHAsset.Rating(rawValue: stars), stars > 0 { request.rating = rating }
                for keyword in keywords { request.addKeyword(keyword) }
            }
            guard let placeholder = request.placeholderForCreatedAsset else { return }
            created.withLock { $0 = placeholder.localIdentifier }
            if let collection, let change = PHAssetCollectionChangeRequest(for: collection) {
                change.addAssets([placeholder] as NSArray)
            }
        }
        guard let id = created.withLock({ $0 }) else { throw NotCreated() }
        return id
    }

    func refusedScore(_ error: any Error) -> Bool {
        guard let error = error as? PHPhotosError else { return false }
        return [.accessRestricted, .accessUserDenied, .changeNotSupported, .requestNotSupportedForAsset].contains(error.code)
    }

    /// Only what can't have reached Photos: the album was gone before the
    /// change, or Photos refused the change itself (no access, not
    /// supported, a bad photo, no space). Anything else (a dropped
    /// connection, an interrupted or unclear change) may have added it.
    func addedNothing(_ error: any Error) -> Bool {
        if error is AlbumGone { return true }
        guard let error = error as? PHPhotosError else { return false }
        return [.accessRestricted, .accessUserDenied, .changeNotSupported, .requestNotSupportedForAsset,
                .invalidResource, .notEnoughSpace].contains(error.code)
    }

    /// `.HIF` is HEIF; the data carries no file extension to go by.
    static func contentType(_ name: String) -> UTType {
        switch (name as NSString).pathExtension.lowercased() {
        case "hif", "heif": .heif
        case "heic": .heic
        default: .jpeg
        }
    }

    func requestAccess(full: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: full ? .readWrite : .addOnly)
        return full ? status == .authorized : (status == .authorized || status == .limited)
    }

    func fullAccess() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func albums() async -> [PhotosAlbum] {
        var found: [PhotosAlbum] = []
        func walk(_ list: PHFetchResult<PHCollection>, folders: [String]) {
            list.enumerateObjects { collection, _, _ in
                if let album = collection as? PHAssetCollection {
                    guard album.assetCollectionType == .album, album.canPerform(.addContent) else { return }
                    found.append(PhotosAlbum(id: album.localIdentifier, title: album.localizedTitle ?? "Untitled",
                                             folders: folders, count: album.estimatedAssetCount == NSNotFound ? 0 : album.estimatedAssetCount))
                } else if let folder = collection as? PHCollectionList {
                    walk(PHCollection.fetchCollections(in: folder, options: nil), folders: folders + [folder.localizedTitle ?? "Folder"])
                }
            }
        }
        walk(PHCollectionList.fetchTopLevelUserCollections(with: nil), folders: [])
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func create(_ title: String) async throws -> PhotosAlbum {
        let created = Mutex<String?>(nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            created.withLock { $0 = request.placeholderForCreatedAssetCollection.localIdentifier }
        }
        guard let id = created.withLock({ $0 }) else { throw NotCreated() }
        return PhotosAlbum(id: id, title: title)
    }

    func album(_ id: String) async -> PhotosAlbum? {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              album.canPerform(.addContent) else { return nil }
        return PhotosAlbum(id: id, title: album.localizedTitle ?? "Untitled")
    }

    func alreadyIn(_ album: String, _ items: [PhotosItem]) async -> Set<String> {
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject else {
            return []
        }
        // Names in the album with their creation times.
        var there: [String: [Date]] = [:]
        PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { asset, _, _ in
            guard let date = asset.creationDate else { return }
            for resource in PHAssetResource.assetResources(for: asset) where resource.type == .photo {
                guard let name = resource.filename else { continue }
                there[name.lowercased(), default: []].append(date)
            }
        }
        var keys: Set<String> = []
        for item in items {
            guard let dates = there[item.file.name.lowercased()], let taken = item.captureDate() else { continue }
            if dates.contains(where: { abs($0.timeIntervalSince(taken)) <= 1 }) { keys.insert(item.key) }
        }
        return keys
    }

    func thumbnail(_ album: String, side: CGFloat) async -> UIImage? {
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject,
              let asset = PHAsset.fetchKeyAssets(in: collection, options: nil)?.firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            let once = Mutex(false)
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill,
                                                  options: options) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                guard !degraded || image == nil else { return }
                guard once.withLock({ let was = $0; $0 = true; return !was }) else { return }
                continuation.resume(returning: image)
            }
        }
    }
}

/// Albums used last, newest first (at most three), kept in the app's settings.
enum RecentAlbums {
    static let key = "export.recentAlbums"

    static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func use(_ id: String, _ defaults: UserDefaults = .standard) {
        defaults.set(Array(([id] + load(defaults).filter { $0 != id }).prefix(3)), forKey: key)
    }
}

#if DEBUG
/// Photos for UI tests: two albums, access granted, adds kept in memory.
final class FakePhotos: PhotosLibrary, PhotosAlbums {
    static let shared = FakePhotos()
    private let state = Mutex<(albums: [PhotosAlbum], added: [(name: String, album: String?)])>(
        ([PhotosAlbum(id: "album-coast", title: "Coast 2026", count: 412), PhotosAlbum(id: "album-birds", title: "Birds", folders: ["Nature"], count: 1208)], [])
    )

    var added: Int { state.withLock { $0.added.count } }

    func add(_ data: Data, name: String, stars: Int, keywords: [String], withScore: Bool, album: String?) async throws -> String {
        state.withLock { $0.added.append((name, album)); return "fake-\($0.added.count)" }
    }

    func refusedScore(_ error: any Error) -> Bool { false }
    func addedNothing(_ error: any Error) -> Bool { false }
    func requestAccess(full: Bool) async -> Bool { true }
    func fullAccess() -> PHAuthorizationStatus { .authorized }
    func albums() async -> [PhotosAlbum] { state.withLock { $0.albums } }

    func create(_ title: String) async throws -> PhotosAlbum {
        let album = PhotosAlbum(id: "album-\(UUID().uuidString)", title: title)
        state.withLock { $0.albums.append(album) }
        return album
    }

    func album(_ id: String) async -> PhotosAlbum? { state.withLock { $0.albums.first { $0.id == id } } }

    func alreadyIn(_ album: String, _ items: [PhotosItem]) async -> Set<String> {
        let names = state.withLock { Set($0.added.filter { $0.album == album }.map { $0.name.lowercased() }) }
        return Set(items.filter { names.contains($0.file.name.lowercased()) }.map(\.key))
    }

    func thumbnail(_ album: String, side: CGFloat) async -> UIImage? { nil }
}
#endif
