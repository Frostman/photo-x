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

    @Test func everyCameraFolderInOneList() async throws {
        let fs = Self.card(Self.two), asked = Mutex<[[String]]>([])
        let index = try await Indexer.index(Self.root, using: fs, willRead: { folders in asked.withLock { $0.append(folders) } })
        #expect(index.photos.map(\.id) == ["DCIM/100MSDCF/dsc00001", "DCIM/100MSDCF/dsc00002", "DCIM/101MSDCF/dsc00001"])
        #expect(index.photos[2].photo.raw != nil && index.photos[0].photo.raw == nil, "a RAW never pairs with another folder's HIF")
        #expect(index.photos[0].photo.sidecar != nil && index.photos[2].photo.sidecar == nil)
        #expect(asked.withLock { $0 } == [["DCIM/100MSDCF", "DCIM/101MSDCF"]])
        let card = try #require(index.card)
        #expect(card.folders == ["DCIM/100MSDCF", "DCIM/101MSDCF"] && card.videos == 2 && !card.isDCIM && card.withoutPhotos.isEmpty)
        #expect(index.sidecarFolders == card.folders)
    }

    @Test func dcimItselfAndAnyCase() async throws {
        let dcim = try await Indexer.index(Self.root.appending(path: "DCIM", directoryHint: .isDirectory), using: Self.card(Self.two))
        #expect(dcim.photos.map(\.id) == ["100MSDCF/dsc00001", "100MSDCF/dsc00002", "101MSDCF/dsc00001"] && dcim.card?.isDCIM == true && dcim.card?.videos == 0)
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
        (["DCIM/100MSDCF/notes.txt", "M4ROOT/CLIP/C0001.MP4"], .noPhotosOnCard(videos: 1)),
        (["DCIM/100MSDCF/notes.txt"], .noPhotosOnCard(videos: 0)),
        (["PRIVATE/M4ROOT/CLIP/C0001.MP4", "PRIVATE/M4ROOT/CLIP/C0002.MP4"], .noPhotosOnCard(videos: 2)),
        (["CLIP/C0001.MP4", "CLIP/C0001S03.MP4"], .noPhotosOnCard(videos: 1)),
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
        let fs = Self.card(Self.two), broken = FileSystemError(.list, name: "101MSDCF", code: EIO)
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
        let index = try await Indexer.index(Self.root, using: Self.card(Self.two + ["DCIM/102MSDCF/readme.txt", "DCIM/103MSDCF"]))
        #expect(index.card?.empty == ["DCIM/102MSDCF"] && index.card?.unreadable == [] && index.photos.count == 3)
    }

    /// iOS can answer an empty first listing: every folder is asked again.
    @Test func emptyFirstListingsAreAskedAgain() async throws {
        let index = try await Indexer.index(Self.root, using: EmptyFirstFileSystem(Self.card(Self.two)))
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
        var files = ["M4ROOT/CLIP/C0001.MP4"]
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
        #expect(a.listings - b.listings == 4, "the card, DCIM, and the two on the way to the videos")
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

    /// Photos right in `DCIM` belong to no camera folder: counted, never
    /// looked up one by one.
    @Test func loosePhotosAreCounted() async throws {
        let fs = Self.card(Self.two + (1 ... 9).flatMap { ["DCIM/IMG_\($0).ARW", "DCIM/IMG_\($0).JPG"] }), plain = Self.card(Self.two)
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.count == 3 && index.card?.loosePhotos == 9 && index.card?.otherFolders == 0)
        _ = try await Indexer.index(Self.root, using: plain)
        #expect(fs.counts.attributeLookups == plain.counts.attributeLookups)
    }

    /// A video's name in one folder says nothing about a photo of that name
    /// in another.
    @Test func whatIsntShownIsByFolder() async throws {
        let index = try await Indexer.index(Self.root, using: Self.card(["DCIM/100MSDCF/DSC00001.MP4", "DCIM/100MSDCF/DSC00002.JPG", "DCIM/101MSDCF/DSC00001.JPG"]))
        #expect(index.notShown["DCIM/100MSDCF"] == ["dsc00001.xmp"])
        #expect(index.notShown["DCIM/101MSDCF"] == [])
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
