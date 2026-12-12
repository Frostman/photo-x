import Foundation
import Testing
@testable import PhotoXFiles

/// The folder path and share details shown in the grid's folder info and on Export.
struct FolderDetailsTests {
    typealias D = FolderDetails

    @Test func aShareStartsAtItsNameNotTheRandomMountPath() {
        let root = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd/A1b2C3/photos"
        let p = D.place(path: root + "/2026/11/Coast", kind: .networkShare, volumeRoot: root, volumeName: "photos", deviceName: "iPad")
        #expect(p.place == "photos")
        #expect(p.folders == ["2026", "11", "Coast"])
        // iOS may give one path with /private and the other without.
        let q = D.place(path: "/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd/A1b2C3/photos/2026",
                        kind: .networkShare, volumeRoot: root + "/", volumeName: "photos", deviceName: "iPad")
        #expect(q.place == "photos" && q.folders == ["2026"])
    }

    @Test func aCardStartsAtItsVolume() {
        let root = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/Untitled"
        let p = D.place(path: root + "/DCIM/100MSDCF", kind: .card, volumeRoot: root, volumeName: "Untitled", deviceName: "iPhone")
        #expect(p.place == "Untitled" && p.folders == ["DCIM", "100MSDCF"])
        // The card itself.
        #expect(D.place(path: root, kind: .card, volumeRoot: root, volumeName: "Untitled", deviceName: "iPhone").folders.isEmpty)
        // A folder whose name only starts like the volume's isn't on it.
        let other = D.place(path: root + "2/DCIM", kind: .card, volumeRoot: root, volumeName: "Untitled", deviceName: "iPhone")
        #expect(other.place == "Untitled2" && other.folders == ["DCIM"])
    }

    @Test func thisDevicesFoldersStartWhereFilesShowsThem() {
        let onMy = D.place(path: "/private/var/mobile/Containers/Shared/AppGroup/1234-ABCD/File Provider Storage/Shoots/Coast",
                           kind: .onDevice, volumeRoot: "/", volumeName: "Data", deviceName: "iPad")
        #expect(onMy.place == "On My iPad" && onMy.folders == ["Shoots", "Coast"])
        let icloud = D.place(path: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Photos/2026",
                             kind: .onDevice, volumeRoot: "/", volumeName: "Data", deviceName: "iPhone")
        #expect(icloud.place == "iCloud Drive" && icloud.folders == ["Photos", "2026"])
        let appCloud = D.place(path: "/private/var/mobile/Library/Mobile Documents/iCloud~com~maker~Editor/Documents/Exports",
                               kind: .onDevice, volumeRoot: "/", volumeName: "Data", deviceName: "iPhone")
        #expect(appCloud.place == "iCloud Drive" && appCloud.folders == ["Editor", "Exports"])
        let home = "/private/var/mobile/Containers/Data/Application/5678-EF"
        let mine = D.place(path: home + "/tmp/Imported", kind: .onDevice, volumeRoot: "/private/var", volumeName: "Data",
                           deviceName: "iPhone", appHome: home)
        #expect(mine.place == "PhotoX" && mine.folders == ["tmp", "Imported"], "PhotoX's own storage, not On My iPhone")
        // Another app's folder in On My iPhone.
        let other = D.place(path: "/private/var/mobile/Containers/Data/Application/9999-AA/Documents/Exports",
                            kind: .onDevice, volumeRoot: "/private/var", volumeName: "Data", deviceName: "iPhone", appHome: home)
        #expect(other.place == "On My iPhone" && other.folders == ["Exports"])
        // The simulator keeps the same layout under its device folder.
        let simHome = "/Users/me/Library/Developer/CoreSimulator/Devices/ABC-1/data/Containers/Data/Application/5678-EF"
        let sim = D.place(path: simHome + "/tmp/Fixture", kind: .onDevice, volumeRoot: "/", volumeName: nil,
                          deviceName: "iPad", appHome: simHome)
        #expect(sim.place == "PhotoX" && sim.folders == ["tmp", "Fixture"])
        // A folder named like a system place deeper down doesn't move the start.
        let deep = D.place(path: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/a/File Provider Storage/b",
                           kind: .onDevice, volumeRoot: "/", volumeName: nil, deviceName: "iPad")
        #expect(deep.place == "iCloud Drive" && deep.folders == ["a", "File Provider Storage", "b"])
        // Only whole folder names count.
        let near = D.place(path: "/x/File Provider Storage2/a", kind: .onDevice, volumeRoot: "/", volumeName: nil, deviceName: "iPad")
        #expect(near.place == nil)
        let odd = D.place(path: "/some/where", kind: .onDevice, volumeRoot: "/", volumeName: nil, deviceName: "iPad")
        #expect(odd.place == nil && odd.folders == ["some", "where"])
    }

    @Test func aShareThatCantBeReadStillStartsAtTheShare() {
        let path = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.smbclientd/A1b2C3/photos/2026/Coast"
        #expect(D.kind(path: path) == .networkShare)
        let p = D.place(path: path, kind: .networkShare, volumeRoot: nil, volumeName: nil, deviceName: "iPad")
        #expect(p.place == "photos" && p.folders == ["2026", "Coast"])
        #expect(D.kind(path: "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/Untitled/DCIM") == .card)
    }

    @Test func aRealFolderReadsItsVolume() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "FolderDetailsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let d = D.of(dir, deviceName: "Mac")
        #expect(d.fullPath.hasSuffix(dir.lastPathComponent))
        #expect(d.capacity != nil && d.free != nil)
        #expect(d.server == nil && d.user == nil, "a local folder has no server")
        #expect(d.kind != .networkShare)
    }

    @Test func thePathReadsLikeABreadcrumb() {
        let d = D(kind: .networkShare, place: "photos", folders: ["2026", "Coast"], fullPath: "/x")
        #expect(d.path == "photos › 2026 › Coast")
        #expect(D(kind: .onDevice, place: nil, folders: ["a"], fullPath: "/a").path == "a")
    }

    @Test func theMountSourceGivesServerUserAndShareButNeverAPassword() {
        let a = D.mountSource("//alex@nas.local/photos")
        #expect(a?.server == "nas.local" && a?.user == "alex" && a?.share == "photos")
        let b = D.mountSource("smb://alex:s3cret@192.168.1.20/Photo%20Archive")
        #expect(b?.server == "192.168.1.20" && b?.user == "alex" && b?.share == "Photo Archive")
        let c = D.mountSource("//GUEST:@nas/public")
        #expect(c?.user == "GUEST" && c?.server == "nas")
        let d = D.mountSource("//nas.local/photos")
        #expect(d?.server == "nas.local" && d?.user == nil && d?.share == "photos")
        // No user, only a password: never shown as the user.
        let e = D.mountSource("//:secret@nas/share")
        #expect(e?.user == nil && e?.server == "nas" && e?.share == "share")
        // An "@" in the share or the password doesn't move the server.
        let f = D.mountSource("//alex:secret@nas/photos@home")
        #expect(f?.server == "nas" && f?.user == "alex" && f?.share == "photos@home")
        let g = D.mountSource("//alex:p@ss@nas/x")
        #expect(g?.server == "nas" && g?.user == "alex")
        let h = D.mountSource("//DOMAIN;alex@nas/x")
        #expect(h?.server == "nas" && h?.user == "DOMAIN;alex")
        for source in ["//:secret@nas/share", "//alex:secret@nas/photos@home", "smb://alex:s3cret@192.168.1.20/a"] {
            let m = D.mountSource(source)
            #expect(![m?.server, m?.user, m?.share].contains { $0?.contains("secret") == true || $0?.contains("s3cret") == true })
        }
        // A password with a "/" can't spill into the server or share.
        #expect(D.mountSource("//alex:p/ss@nas/x") == nil)
        #expect(D.mountSource("//nas.local:445/photos")?.server == "nas.local:445")
        #expect(D.mountSource("//[fe80::1]/photos")?.server == "[fe80::1]")
        #expect(D.mountSource("") == nil)
        #expect(D.mountSource("//") == nil)
    }
}
