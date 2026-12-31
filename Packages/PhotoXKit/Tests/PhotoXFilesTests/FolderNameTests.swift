import Foundation
import Testing
@testable import PhotoXFiles

/// What a card is called on screen: its volume's name, never the ID iOS
/// mounts it under.
struct FolderNameTests {
    /// A mount path of its own for each test (names seen are kept).
    static func mount(_ id: String = UUID().uuidString) -> String { "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/\(id)" }
    static func name(_ path: String) -> String { FolderName.of(URL(filePath: path, directoryHint: .isDirectory)) }

    @Test func aCardHasItsVolumesName() {
        let root = Self.mount()
        #expect(Self.name(root) == "Card", "not read yet")
        FolderName.remember(["Untitled", nil], root: root)
        #expect(Self.name(root) == "Untitled")
        // iOS gives the same place with and without /private.
        #expect(Self.name(String(root.dropFirst("/private".count))) == "Untitled")
        #expect(Self.name(root + "/DCIM/100MSDCF") == "100MSDCF", "a folder on it has its own")
        FolderName.remember(["WEDDING"], root: root + "/")
        #expect(Self.name(root) == "WEDDING", "renamed")
    }

    @Test func anIDIsNeverAName() {
        let id = UUID().uuidString
        #expect(FolderName.shown([id, "EOS_DIGITAL"]) == "EOS_DIGITAL")
        #expect(FolderName.shown([nil, "", " ", id.lowercased()]) == "Untitled")
        #expect(FolderName.shown([]) == "Untitled")
        // A drive mounted by its name keeps it, and so does a folder of the
        // user's that happens to be called like an ID.
        #expect(Self.name(Self.mount("T7")) == "T7")
        #expect(Self.name("/private/var/mobile/Containers/Shared/AppGroup/1/File Provider Storage/\(id)") == id)
    }

    /// Only the volume itself: a folder on it, or on a share, can be called
    /// like an ID.
    @Test func aFolderOnACardCalledLikeAnIDKeepsItsName() {
        let id = UUID().uuidString, share = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd/A1b2C3/photos"
        #expect(Self.name(Self.mount() + "/\(id)") == id && Self.name(Self.mount() + "/stuff/\(id)") == id)
        #expect(Self.name(share + "/\(id)") == id)
        #expect(Self.name("/Volumes/\(id)") == "Card" && Self.name("/Volumes/T7/\(id)") == id)
        #expect(FolderName.of(name: id) == "Card" && FolderName.of(name: "100MSDCF") == "100MSDCF")
    }

    /// As a volume is read (`FolderLocation.of`), wherever it says it is.
    @Test func readingAVolumeKeepsItsName() {
        func url(_ path: String) -> URL { URL(filePath: path, directoryHint: .isDirectory) }
        let a = Self.mount(), b = Self.mount(), c = Self.mount()
        // The card itself, and a folder on one.
        #expect(FolderLocation.cardName(url(a), names: [url(a).lastPathComponent, "Untitled"], root: String(a.dropFirst("/private".count))) == "Untitled")
        #expect(FolderLocation.cardName(url(b + "/DCIM"), names: ["WEDDING"], root: b) == "WEDDING")
        // One that gives its place another way, or none.
        #expect(FolderLocation.cardName(url(c), names: [nil, ""], root: nil) == "Untitled")
        #expect([a, b, c].map(Self.name) == ["Untitled", "WEDDING", "Untitled"])
        #expect(FolderLocation.cardName(url(Self.mount() + "/DCIM"), names: ["X"], root: nil) == "X" && Self.name(a + "/DCIM") == "DCIM")
    }

    @Test func whereACardIsSaysItsNameToo() {
        let root = Self.mount()
        typealias D = FolderDetails
        // Pulled out before it could be read.
        let gone = D.place(path: root + "/DCIM/100MSDCF", kind: .card, volumeRoot: nil, volumeName: nil, deviceName: "iPad")
        #expect(gone.place == "Card" && gone.folders == ["DCIM", "100MSDCF"])
        FolderName.remember(["Untitled"], root: root)
        let seen = D.place(path: root + "/DCIM/100MSDCF", kind: .card, volumeRoot: nil, volumeName: nil, deviceName: "iPad")
        #expect(seen.place == "Untitled" && seen.folders == ["DCIM", "100MSDCF"])
        #expect(D.place(path: root, kind: .card, volumeRoot: nil, volumeName: nil, deviceName: "iPad").place == "Untitled")
        #expect(D.place(path: root, kind: .card, volumeRoot: root, volumeName: nil, deviceName: "iPad").place == "Untitled")
    }
}
