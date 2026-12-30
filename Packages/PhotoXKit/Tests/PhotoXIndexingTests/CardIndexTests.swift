import Foundation
import PhotoXFiles
import PhotoXMetadata
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXIndexing

/// A camera card opened as one shoot: every camera folder in `DCIM`.
struct CardIndexTests {
    static let root = URL(filePath: "/card/", directoryHint: .isDirectory)

    static func card(_ files: [String]) -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        for file in files { fs.add("/card/" + file, data: Data(file.utf8)) }
        return fs
    }

    static let two = ["DCIM/101MSDCF/DSC00001.ARW", "DCIM/101MSDCF/DSC00001.HIF", "DCIM/100MSDCF/DSC00002.HIF", "DCIM/100MSDCF/DSC00001.HIF",
                      "DCIM/100MSDCF/DSC00001.xmp", "M4ROOT/CLIP/C0001.MP4", "M4ROOT/CLIP/C0001M01.XML", "M4ROOT/CLIP/C0002.MP4", "M4ROOT/SUB/C0001S03.MP4",
                      "AVF_INFO/AVIN0001.BNP"]

    /// The same without its videos.
    static let photosOnly = two.filter { !$0.hasPrefix("M4ROOT") }

    @Test func everyCameraFolderInOneList() async throws {
        let fs = Self.card(Self.two), asked = Mutex<[[String]]>([])
        let index = try await Indexer.index(Self.root, using: fs, willRead: { folders in asked.withLock { $0.append(folders) } })
        #expect(index.photos.map(\.id) == ["DCIM/100MSDCF/dsc00001", "DCIM/100MSDCF/dsc00002", "DCIM/101MSDCF/dsc00001", "M4ROOT/CLIP/c0001", "M4ROOT/CLIP/c0002"])
        #expect(index.photos[2].photo.raw != nil && index.photos[0].photo.raw == nil, "a RAW never pairs with another folder's HIF")
        #expect(index.photos[0].photo.sidecar != nil && index.photos[2].photo.sidecar == nil)
        #expect(asked.withLock { $0 } == [["DCIM/100MSDCF", "DCIM/101MSDCF", "M4ROOT/CLIP"]])
        let card = try #require(index.card)
        #expect(card.folders == ["DCIM/100MSDCF", "DCIM/101MSDCF"] && card.videos == "M4ROOT/CLIP" && !card.isDCIM && card.withoutPhotos.isEmpty)
        #expect(index.sidecarFolders == card.folders + ["M4ROOT/CLIP"])
    }

    @Test func dcimItselfAndAnyCase() async throws {
        let dcim = try await Indexer.index(Self.root.appending(path: "DCIM", directoryHint: .isDirectory), using: Self.card(Self.two))
        #expect(dcim.photos.map(\.id) == ["100MSDCF/dsc00001", "100MSDCF/dsc00002", "101MSDCF/dsc00001"] && dcim.card?.isDCIM == true && dcim.card?.videos == nil)
        let lower = try await Indexer.index(Self.root, using: Self.card(["dcim/100msdcf/dsc00001.jpg"]))
        #expect(lower.photos.map(\.id) == ["dcim/100msdcf/dsc00001"])
    }

    /// Photos right in the folder: it's opened as always, `DCIM` or not.
    @Test func aFolderWithItsOwnPhotosIsNoCard() async throws {
        let index = try await Indexer.index(Self.root, using: Self.card(Self.two + ["DSC09999.JPG"]))
        #expect(index.photos.map(\.id) == ["dsc09999"] && index.card == nil && index.sidecarFolders == [""])
    }

    static let others: [([String], IndexError)] = [
        // Folders that only look like a camera's, outside DCIM.
        (["20261224/DSC00001.JPG", "20261225/DSC00001.JPG"], .noPhotos),
        (["DCIM/Keepers/DSC00001.JPG"], .noPhotos),
        (["DCIM/099MSDCF/DSC00001.JPG", "DCIM/1000MSDCF/DSC00001.JPG", "DCIM/100MSDC/DSC00001.JPG"], .noPhotos),
        (["DCIM"], .noPhotos),   // a file called DCIM
        (["DCIM/100APPLE/IMG_0001.HEIC", "DCIM/202612__/IMG_0002.HEIC"], .phonePhotos),
        (["DCIM/100MSDCF/notes.txt"], .noPhotosOnCard),
        (["DCIM/100MSDCF/notes.txt", "M4ROOT/CLIP/notes.txt"], .noPhotosOnCard),
    ]

    @Test(arguments: others.indices) func whatIsntACardOfPhotos(_ i: Int) async throws {
        let (files, error) = Self.others[i]
        await #expect(throws: error) { try await Indexer.index(Self.root, using: Self.card(files)) }
    }

    @Test func folderNames() {
        for name in ["100MSDCF", "999_0A1b", "10041224", "101canon"] { #expect(CardLayout.isCameraFolder(name)) }
        for name in ["099MSDCF", "100MSDC", "100MSDCF ", "1000MSDCF", "10AMSDCF", "100MS-CF", "١٠٠MSDCF", ""] { #expect(!CardLayout.isCameraFolder(name)) }
        for name in ["DCIM/100APPLE", "100andro", "202612__"] { #expect(CardLayout.isPhoneFolder(name)) }
        #expect(!CardLayout.isPhoneFolder("DCIM/100MSDCF") && !CardLayout.isPhoneFolder("100AB1__"))
    }

    /// A camera folder that can't be listed: the rest opens, and nothing is
    /// said about its photos. Only when none can be is the card refused.
    @Test func aFolderThatCantBeListed() async throws {
        let fs = Self.card(Self.photosOnly), broken = FileSystemError(.list, name: "101MSDCF", code: EIO)
        fs.fail("/card/DCIM/101MSDCF", with: broken)
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.map(\.id) == ["DCIM/100MSDCF/dsc00001", "DCIM/100MSDCF/dsc00002"])
        #expect(index.card?.unreadable == ["DCIM/101MSDCF"] && index.sidecarFolders == ["DCIM/100MSDCF"] && index.card?.withoutPhotos == ["DCIM/101MSDCF"])
        fs.fail("/card/DCIM/100MSDCF", with: broken)
        await #expect(throws: IndexError.cannotList(broken)) { try await Indexer.index(Self.root, using: fs) }
        fs.clearFailures()
        let gone = FileSystemError(.list, name: "DCIM", code: EIO)
        fs.fail("/card/DCIM", with: gone)
        await #expect(throws: IndexError.cannotList(gone)) { try await Indexer.index(Self.root, using: fs) }
    }

    @Test func aFolderWithoutPhotosAndAFileCalledLikeOne() async throws {
        let index = try await Indexer.index(Self.root, using: Self.card(Self.photosOnly + ["DCIM/102MSDCF/readme.txt", "DCIM/103MSDCF"]))
        #expect(index.card?.empty == ["DCIM/102MSDCF"] && index.card?.unreadable == [] && index.photos.count == 3)
    }

    /// iOS can answer an empty first listing: every folder is asked again.
    @Test func emptyFirstListingsAreAskedAgain() async throws {
        let index = try await Indexer.index(Self.root, using: EmptyFirstFileSystem(Self.card(Self.photosOnly)))
        #expect(index.photos.count == 3 && index.card?.empty == [])
    }

    /// A sidecar saved after `willRead` is in the index: the folders are
    /// listed only then.
    @Test func whatIsSavedWhileOpeningIsSeen() async throws {
        let fs = Self.card(Self.two)
        let index = try await Indexer.index(Self.root, using: fs, willRead: { _ in fs.add("/card/DCIM/101MSDCF/DSC00001.xmp", data: Data("x".utf8)) })
        #expect(index.photos[2].photo.sidecar != nil)
    }

    /// Opening a card reads exactly what opening its folders one by one
    /// does, and lists only a few folders more.
    @Test func aCardReadsNoMoreThanItsFolders() async throws {
        var files = ["AVF_INFO/a.txt"]
        for folder in ["100MSDCF", "101MSDCF", "102MSDCF"] {
            for i in 1 ... 20 { for ext in ["ARW", "HIF", "xmp"] { files.append("DCIM/\(folder)/DSC\(1000 + i).\(ext)") } }
        }
        let whole = Self.card(files), single = Self.card(files)
        #expect(try await Indexer.index(Self.root, using: whole).photos.count == 60)
        for folder in ["100MSDCF", "101MSDCF", "102MSDCF"] {
            _ = try await Indexer.index(Self.root.appending(path: "DCIM/\(folder)", directoryHint: .isDirectory), using: single)
        }
        let (a, b) = (whole.counts, single.counts)
        #expect(a.reads == b.reads && a.attributeLookups == b.attributeLookups && a.bytesRead == b.bytesRead)
        #expect(a.listings - b.listings == 2, "the card and DCIM")
    }

    /// A burst that runs into the next camera folder is two.
    @Test func aBurstStopsAtItsFolder() {
        func frame(_ i: Int, _ folder: String) -> BurstDetector.Frame {
            .init(time: Double(i) * 0.1, fileIndex: i, sequenceNumber: i + 1, releaseMode: 2, folder: folder)
        }
        let frames = (0 ..< 6).map { frame($0, $0 < 4 ? "DCIM/100MSDCF" : "DCIM/101MSDCF") }
        #expect(Bursts(frames: frames).ranges == [0 ..< 4, 4 ..< 6])
        #expect(Bursts(frames: (0 ..< 6).map { frame($0, "") }).ranges == [0 ..< 6])
    }

    /// `Keepers` in a real `DCIM`: counted, not shown.
    @Test func otherFoldersAreCounted() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "photox-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for file in ["DCIM/100MSDCF/DSC00001.JPG", "DCIM/Keepers/DSC00001.JPG", "DCIM/notes.txt"] {
            let url = root.appending(path: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: url)
        }
        let index = try await Indexer.index(root, using: LocalFileSystem())
        #expect(index.photos.count == 1 && index.card?.otherFolders == 1)
    }

    /// Two cameras' folders and the clips in one line of time; by folder on
    /// request, the videos last.
    @Test func photosAndVideosOfACard() async throws {
        let fs = MemoryFileSystem()
        func at(_ minute: Int) -> String { "2026-01-02T03:0\(minute):00-08:00" }
        fs.add("/card/DCIM/100MSDCF/DSC09999.JPG", data: SyntheticClip.thumbnail(created: at(1)))
        fs.add("/card/DCIM/101MSDCF/DSC00001.JPG", data: SyntheticClip.thumbnail(created: at(3)))
        fs.add("/card/DCIM/101MSDCF/DSC00002.JPG", data: SyntheticClip.thumbnail(created: at(5)))
        for (n, minute) in [(1, 2), (2, 4)] {
            let clip = SyntheticClip(material: n, created: at(minute))
            fs.add("/card/PRIVATE/M4ROOT/CLIP/C000\(n).MP4", data: clip.mp4)
            fs.add("/card/PRIVATE/M4ROOT/SUB/C000\(n)S03.MP4", data: clip.mp4)
            fs.add("/card/PRIVATE/M4ROOT/THMBNL/C000\(n)T01.JPG", data: SyntheticClip.thumbnail(created: at(minute)))
        }
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.map(\.photo.stem) == ["DSC09999", "C0001", "DSC00001", "C0002", "DSC00002"])
        #expect(index.photos.filter { $0.photo.clip != nil }.allSatisfy { $0.photo.clip?.proxy != nil && $0.thumbnail != nil })
        let folders = index.ordered(byFolder: true)
        #expect(folders.photos.map(\.photo.stem) == ["DSC09999", "DSC00001", "DSC00002", "C0001", "C0002"])
        #expect(folders.ordered(byFolder: false) == index)
        let groups = FolderGroup.groups(of: folders)
        #expect(groups.map(\.title) == ["100MSDCF", "101MSDCF", "Videos"] && groups.map(\.photos) == [0 ..< 1, 1 ..< 3, 3 ..< 5] && groups.map(\.clips) == [0, 0, 2])
        #expect(FolderGroup.groups(of: index).map(\.count) == [1, 2, 2], "the same folders whatever the order")
    }

    /// What a card without videos has: nothing about them, and two listings
    /// on the way there and one of `CLIP` (each empty one asked twice).
    @Test func aCardWithoutVideos() async throws {
        let fs = Self.card(Self.photosOnly + ["PRIVATE/M4ROOT/CLIP/.keep", "PRIVATE/M4ROOT/MEDIAPRO.XML"])
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.count == 3 && index.card?.videos == nil && index.card?.unreadable == [])
        #expect(index.withoutPhotos == ["PRIVATE/M4ROOT/CLIP"], "what waits there is kept")
        let plain = Self.card(Self.photosOnly)
        _ = try await Indexer.index(Self.root, using: plain)
        #expect(fs.counts.listings - plain.counts.listings <= 4)
    }

    /// Someone's folder called Clip beside `DCIM` doesn't hide the card's.
    @Test func anotherClipFolderBesideDCIM() async throws {
        let index = try await Indexer.index(Self.root, using: Self.card(["Clip/DSC9.JPG", "DCIM/100MSDCF/DSC1.JPG", "PRIVATE/M4ROOT/CLIP/C0001.MP4"]))
        #expect(index.photos.map(\.id) == ["DCIM/100MSDCF/dsc1", "PRIVATE/M4ROOT/CLIP/c0001"])
    }

    /// The videos' folder can't be read: the photos open, and it's said,
    /// also when it's a folder on the way there.
    @Test(arguments: ["/card/M4ROOT/CLIP", "/card/M4ROOT"]) func videosThatCantBeRead(_ folder: String) async throws {
        let fs = Self.card(["DCIM/100MSDCF/DSC00001.JPG", "M4ROOT/CLIP/C0001.MP4", "M4ROOT/THMBNL/C0001T01.JPG"])
        for path in Set([folder, "/card/M4ROOT/CLIP"]) { fs.fail(path, with: FileSystemError(.list, name: "x", code: EIO)) }
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.count == 1 && index.card?.unreadable == ["M4ROOT/CLIP"] && index.withoutPhotos == ["M4ROOT/CLIP"])
        // Only videos, and they can't be read: an error, not "no photos".
        fs.delete("/card/DCIM/100MSDCF/DSC00001.JPG")
        await #expect(throws: IndexError.cannotList(FileSystemError(.list, name: "x", code: EIO))) { try await Indexer.index(Self.root, using: fs) }
    }

    /// Photos right in `DCIM` belong to no camera folder: counted, never
    /// looked up one by one.
    @Test func loosePhotosAreCounted() async throws {
        let fs = Self.card(Self.two + (1 ... 9).flatMap { ["DCIM/IMG_\($0).ARW", "DCIM/IMG_\($0).JPG"] }), plain = Self.card(Self.two)
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.count == 5 && index.card?.loosePhotos == 9 && index.card?.otherFolders == 0)
        _ = try await Indexer.index(Self.root, using: plain)
        #expect(fs.counts.attributeLookups == plain.counts.attributeLookups)
    }

    /// A video in one folder and a photo of its name in another are two.
    @Test func aVideoAndAPhotoOfOneName() async throws {
        let index = try await Indexer.index(Self.root, using: Self.card(["DCIM/100MSDCF/DSC00001.MP4", "DCIM/100MSDCF/DSC00002.JPG", "DCIM/101MSDCF/DSC00001.JPG"]))
        #expect(index.photos.count == 3 && index.notShown["DCIM/100MSDCF"] == [], "a camera that puts its videos there")
        #expect(index.photos.first { $0.photo.clip != nil }?.id == "DCIM/100MSDCF/dsc00001")
    }

    @Test func shownNames() {
        func names(_ folders: [String]) -> [String] {
            let names = ShootNames(cameraFolders: folders)
            return folders.map { names.name("DSC08871", in: $0) }
        }
        #expect(names(["DCIM/100MSDCF"]) == ["DSC08871"])
        #expect(names(["DCIM/100MSDCF", "DCIM/101MSDCF"]) == ["100/DSC08871", "101/DSC08871"])
        #expect(names(["DCIM/100ALPHA", "DCIM/100MSDCF", "DCIM/101MSDCF"]) == ["100ALPHA/DSC08871", "100MSDCF/DSC08871", "101MSDCF/DSC08871"])
        #expect(ShootNames(cameraFolders: ["100MSDCF", "101MSDCF"]).name("C0001", in: "M4ROOT/CLIP") == "C0001")
        #expect(ShootNames.plain.name("DSC08871", in: "CLIP") == "DSC08871")
    }
}

/// Every folder lists empty the first time.
private final class EmptyFirstFileSystem: FileSystem {
    let base: MemoryFileSystem
    private let listed = Mutex<Set<String>>([])
    init(_ base: MemoryFileSystem) { self.base = base }
    func names(in folder: URL) throws(FileSystemError) -> [String] {
        if listed.withLock({ $0.insert(folder.path).inserted }) { return [] }
        return try base.names(in: folder)
    }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(file, offset: offset, length: length) }
}
