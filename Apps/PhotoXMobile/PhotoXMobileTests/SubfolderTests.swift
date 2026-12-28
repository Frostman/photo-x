import Foundation
import PhotoXFiles
@testable import PhotoXIndexing
import PhotoXModel
@testable import PhotoXSidecar
import Testing
@testable import PhotoXMobile

/// A shoot whose photos are in subfolders of the folder that was opened:
/// each keeps its sidecar, and its unsaved changes, in its own folder.
@MainActor struct SubfolderTests {
    static let root = URL(filePath: "/card/", directoryHint: .isDirectory)
    static let volume = VolumeIdentity(kind: .volumeUUID, value: "CARD")

    static func photo(_ stem: String, in folder: String) -> IndexedPhoto {
        let file = PhotoFile(fingerprint: FileFingerprint(name: stem + ".HIF", size: 10, modificationTimeNanos: 1), role: .compressed, folder: folder)
        return IndexedPhoto(photo: Photo(stem: stem, compressed: file), metadata: nil, thumbnail: nil, embeddedJPEGs: [], sidecar: .none, problem: nil)
    }

    static func shoot(_ photos: [IndexedPhoto]) -> WindowModel.Shoot {
        WindowModel.Shoot(folder: root, folderName: "card", location: FolderLocation.of(root),
                          index: ShootIndex(folder: root, photos: photos, otherFiles: 0, sidecarFolders: Set(photos.map(\.photo.folder)).sorted()),
                          volume: volume)
    }

    @Test func aPlainShootKeepsItsSidecarsInTheFolderItself() throws {
        let shoot = Self.shoot([Self.photo("DSC00001", in: "")])
        #expect(shoot.subfolders == [""])
        let location = shoot.sidecarLocation(of: shoot.index.photos[0].photo, on: Self.volume)
        #expect(location == SidecarLocation(folder: Self.root, volume: Self.volume, stem: "DSC00001"))
        #expect(shoot.photoID(at: location) == "dsc00001")
    }

    @Test func aSaveResultFindsItsPhotoByFolderAndName() throws {
        let a = Self.photo("DSC00001", in: "100MSDCF"), b = Self.photo("DSC00001", in: "101MSDCF")
        var shoot = Self.shoot([a, b])
        #expect(shoot.subfolders == ["100MSDCF", "101MSDCF"])
        let where2 = shoot.sidecarLocation(of: b.photo, on: Self.volume)
        #expect(where2.folder.path == "/card/101MSDCF" && where2.sidecarName == "DSC00001.xmp")
        #expect(shoot.photoID(at: where2) == b.id)
        #expect(shoot.isSidecar(where2, of: b.photo) && !shoot.isSidecar(where2, of: a.photo))

        let five = SidecarIntent(rating: .some("5"))
        let event = SidecarWriteQueue.Event(location: where2, status: .pending(intended: five.applied(to: .empty)), pending: five, baseline: .empty)
        WindowModel.apply(event, to: try #require(shoot.photoID(at: event.location)), in: &shoot, now: .now)
        #expect(shoot.score(b.id).rating.stars == 5)
        #expect(shoot.score(a.id).rating.stars == 0, "its namesake in the other folder is untouched")
    }

    @Test func aFolderThatIsntTheShootsHasNoPhotoHere() {
        let shoot = Self.shoot([Self.photo("C0001", in: "CLIP")])
        let elsewhere = SidecarLocation(folder: Self.root, volume: Self.volume, stem: "C0001")
        #expect(shoot.photoID(at: elsewhere) == nil)
    }

    @Test func aSubfoldersAccessIsThePickedFolders() {
        let access = FolderAccess()
        let clip = ShootFolder.url("CLIP", in: Self.root)
        #expect(access.root(of: clip) == clip, "never opened: itself")
        access.opened(Self.root, sidecarsIn: [clip])
        #expect(access.root(of: clip) == Self.root && access.root(of: Self.root) == Self.root)
        // Picked itself since: its own grant covers it.
        access.opened(clip, sidecarsIn: [clip])
        #expect(access.root(of: clip) == clip)
    }
}
