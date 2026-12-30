import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Synchronization
import Testing
@testable import PhotoXIndexing

/// A folder opened with its subfolders as one shoot.
struct FolderTreeTests {
    static let root = URL(filePath: "/trip/", directoryHint: .isDirectory)

    static func trip(_ files: [String]) -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        for file in files { fs.add("/trip/" + file, data: Data(file.utf8)) }
        return fs
    }

    /// Opens it, answering `choice`; returns the question asked, if any.
    static func open(_ fs: some FileSystem, _ choice: FolderChoice = .withSubfolders,
                     willRead: @Sendable ([String]) async throws -> Void = { _ in }) async throws -> (index: ShootIndex, asked: FolderQuestion?) {
        let asked = Mutex<FolderQuestion?>(nil)
        let index = try await Indexer.index(root, using: fs, ask: { question in
            asked.withLock { $0 = question }
            return choice
        }, willRead: willRead)
        return (index, asked.withLock { $0 })
    }

    @Test func onlySubfoldersOpenWithoutAsking() async throws {
        let claimed = Mutex<[[String]]>([])
        let (index, asked) = try await Self.open(Self.trip(["Day 10/DSC00001.JPG", "Day 2/Sunset/DSC00001.JPG", "Day 2/DSC00002.ARW", "Day 2/DSC00002.HIF", "notes/a.txt"]),
                                                 willRead: { folders in claimed.withLock { $0.append(folders) } })
        #expect(asked == nil)
        #expect(index.photos.map(\.id) == ["Day 2/dsc00002", "Day 2/Sunset/dsc00001", "Day 10/dsc00001"])
        #expect(index.tree?.folders == ["Day 2", "Day 2/Sunset", "Day 10"] && index.card == nil && index.withoutPhotos.isEmpty)
        #expect(claimed.withLock { $0 } == [["Day 2", "Day 2/Sunset", "Day 10"]], "once, before any is read")
    }

    @Test(arguments: [FolderChoice.thisFolder, .withSubfolders, .cancel]) func ownPhotosAndSubfoldersAsk(choice: FolderChoice) async throws {
        let fs = Self.trip(["DSC00009.JPG", "Old/DSC00001.JPG", "Old/DSC00002.JPG", "Old/Older/DSC00001.JPG"])
        guard choice != .cancel else {
            await #expect(throws: CancellationError.self) { try await Self.open(fs, choice) }
            #expect(fs.counts.attributeLookups == 0 && fs.counts.reads.isEmpty, "asked before any photo is looked at")
            return
        }
        let (index, asked) = try await Self.open(fs, choice)
        #expect(asked == FolderQuestion(own: 1, deeper: 3, folders: 2, isBig: false))
        #expect(index.photos.count == (choice == .thisFolder ? 1 : 4) && index.photos[0].id == "dsc00009", "its own come first")
        #expect((index.tree == nil) == (choice == .thisFolder))
    }

    /// Clips count too, and are told apart.
    @Test func clipsInTheQuestion() async throws {
        let (index, asked) = try await Self.open(Self.trip(["DSC1.JPG", "C0001.MP4", "Day 1/C0002.MP4", "M4ROOT/CLIP/C0003.MP4", "M4ROOT/THMBNL/C0003T01.JPG"]))
        #expect(asked == FolderQuestion(own: 2, deeper: 2, folders: 2, isBig: false, ownClips: 1, deeperClips: 2))
        #expect(index.photos.count == 4)
    }

    /// Nothing to ask, and nothing extra listed but the subfolders.
    @Test func subfoldersWithoutPhotosDontAsk() async throws {
        let fs = Self.trip(["DSC00001.JPG", "Notes/a.txt", ".hidden/DSC00001.JPG", "@eaDir/DSC00001.JPG", "Library.photoslibrary/DSC00001.JPG", "Cat.lrdata/x/DSC00001.JPG"])
        let (index, asked) = try await Self.open(fs)
        #expect(asked == nil && index.photos.count == 1 && index.tree == nil && index.sidecarFolders == [""])
        #expect(fs.counts.listings == 2, "the folder and Notes")
        // Without subfolders: one listing, as ever.
        let plain = Self.trip(["DSC00001.JPG", "DSC00001.xmp"])
        _ = try await Self.open(plain)
        #expect(plain.counts.listings == 1)
    }

    @Test func veryManyAskFirst() async throws {
        let (index, asked) = try await Self.open(Self.trip((1 ... 101).map { "F\($0)/DSC00001.JPG" }))
        #expect(asked == FolderQuestion(own: 0, deeper: 101, folders: 101, isBig: true) && index.photos.count == 101)
        #expect(index.photos.prefix(2).map(\.id) == ["F1/dsc00001", "F2/dsc00001"])
    }

    /// A card is still a card; copies of several are folders.
    @Test func cardsAreFoundFirst() async throws {
        #expect(try await Self.open(Self.trip(["DCIM/100MSDCF/DSC00001.JPG", "Other/DSC00001.JPG"])).index.card != nil)
        let two = try await Self.open(Self.trip(["A/DCIM/100MSDCF/DSC00001.JPG", "B/DCIM/100MSDCF/DSC00001.JPG"])).index
        #expect(two.card == nil && two.photos.map(\.id) == ["A/DCIM/100MSDCF/dsc00001", "B/DCIM/100MSDCF/dsc00001"])
        let phone = try await Self.open(Self.trip(["DCIM/100APPLE/IMG_0001.JPG", "DCIM/101APPLE/IMG_0001.JPG"])).index
        #expect(phone.card == nil && phone.tree?.folders.count == 2)
        // The camera's JPG thumbnails of its videos are never photos.
        let videos = ["PRIVATE/M4ROOT/CLIP/C0001.MP4", "PRIVATE/M4ROOT/THMBNL/C0001T01.JPG", "AVF_INFO/x/DSC00001.JPG"]
        #expect(try await Self.open(Self.trip(["DCIM/100MSDCF/a.txt"] + videos)).index.photos.map(\.id) == ["PRIVATE/M4ROOT/CLIP/c0001"])
        let only = try await Self.open(Self.trip(videos)).index
        #expect(only.photos.map(\.id) == ["PRIVATE/M4ROOT/CLIP/c0001"] && only.card == nil && only.tree == nil)
        // A card inside a folder of others: one group, its videos in it.
        let inside = try await Self.open(Self.trip(["Card A/DCIM/100MSDCF/DSC00001.JPG", "Card A/Extra/DSC00001.JPG", "B/DSC1.JPG"] + videos.map { "Card A/" + $0 })).index
        #expect(FolderGroup.groups(of: inside).map { "\($0.id) \($0.count) \($0.clips)" } == ["B 1 0", "Card A 2 1", "Card A/Extra 1 0"])
        #expect(inside.photos.first { $0.photo.clip != nil }?.photo.clip?.thumbnail != nil)
        // Videos beside a folder that isn't the camera's: both.
        let edits = try await Self.open(Self.trip(videos + ["Edits/DSC1.JPG"])).index
        #expect(FolderGroup.groups(of: edits).map(\.title) == ["Edits", "Videos"])
        // Someone's own folders, called alike: every one is there.
        let own = try await Self.open(Self.trip(["Trip/Clip/DSC1.JPG", "Trip/Sub/DSC1.JPG", "Trip/General/DSC1.JPG"])).index
        #expect(own.tree?.folders == ["Trip/Clip", "Trip/General", "Trip/Sub"])
        // Renamed, it's still the camera's folder of videos.
        let renamed = try await Self.open(Self.trip(["Wedding/CLIP/C0001.MP4", "Wedding/THMBNL/C0001T01.JPG", "Other/DSC1.JPG"])).index
        #expect(renamed.photos.map(\.id) == ["Other/dsc1", "Wedding/CLIP/c0001"])
    }

    @Test func aFolderThatCantBeListed() async throws {
        let fs = Self.trip(["A/DSC00001.JPG", "B/DSC00001.JPG"])
        fs.fail("/trip/B", with: FileSystemError(.list, name: "B", code: EACCES))
        let index = try await Self.open(fs).index
        #expect(index.photos.count == 1 && index.unreadable == ["B"] && index.withoutPhotos == ["B"])
        fs.fail("/trip/A", with: FileSystemError(.list, name: "A", code: EACCES))
        await #expect(throws: IndexError.cannotList(FileSystemError(.list, name: "A", code: EACCES))) {
            // Which is asked first isn't set: the same kind either way.
            do { _ = try await Self.open(fs) } catch IndexError.cannotList(let e) { throw IndexError.cannotList(FileSystemError(.list, name: "A", code: e.code)) }
        }
    }

    /// It couldn't be listed at first: what's inside it was never found, so
    /// it isn't half shown when it can be a moment later.
    @Test func aFolderThatComesBackWaitsForTryAgain() async throws {
        let fs = Self.trip(["A/DSC00001.JPG", "B/DSC00001.JPG", "B/Deeper/DSC00001.JPG"])
        fs.fail("/trip/B", with: FileSystemError(.list, name: "B", code: ETIMEDOUT))
        let index = try await Self.open(fs, willRead: { _ in fs.clearFailures() }).index
        #expect(index.photos.map(\.id) == ["A/dsc00001"] && index.unreadable == ["B"])
        #expect(try await Self.open(fs).index.photos.count == 3)
    }

    /// Photos at the first listing, none at the second: not called empty.
    @Test func aFolderThatEmptiesIsntForgotten() async throws {
        let fs = Self.trip(["A/DSC00001.JPG", "B/DSC00001.JPG", "B/notes.txt"])
        let index = try await Self.open(fs, willRead: { _ in fs.delete("/trip/B/DSC00001.JPG") }).index
        #expect(index.photos.count == 1 && index.unreadable == ["B"])
    }

    /// A server that shows a link back up as a plain folder: not walked
    /// again, and said.
    @Test func aFolderInsideItself() async throws {
        let loop = LoopingFileSystem(Self.trip(["Day 1/DSC00001.JPG", "Day 2/DSC00001.JPG"]))
        let index = try await Self.open(loop).index
        #expect(index.photos.map(\.id) == ["Day 1/dsc00001", "Day 2/dsc00001"] && index.tree?.notFollowed == ["Day 2/Up"] && index.unreadable.isEmpty)
        // No answer while it's checked: left out, not shown twice.
        let silent = LoopingFileSystem(Self.trip(["Day 1/DSC00001.JPG", "Day 2/DSC00001.JPG"]), silentBelow: "/trip/Day 2/Up/Day 2")
        let unsure = try await Self.open(silent).index
        #expect(unsure.photos.count == 2 && unsure.tree?.notFollowed == ["Day 2/Up"])
        // Very deep: said too.
        let deep = (1 ... 18).map { "F\($0)" }.joined(separator: "/")
        let cut = try await Self.open(Self.trip(["A/DSC00001.JPG", deep + "/DSC00001.JPG"])).index
        #expect(cut.photos.count == 1 && cut.tree?.notFollowed.count == 1)
    }

    /// Year, month and day folders with the same names at every level are
    /// all real.
    @Test func foldersThatOnlyLookAlike() async throws {
        let parts = ["01", "02", "03"]
        let files = parts.flatMap { month in parts.map { "2027/\(month)/\($0)/DSC00001.JPG" } }
        let index = try await Self.open(Self.trip(files + ["2028/01/01/DSC00001.JPG"])).index
        #expect(index.photos.count == 10 && index.tree?.notFollowed == [] && index.unreadable.isEmpty)
        // One name at each level, too.
        #expect(try await Self.open(Self.trip(["Photos/Photos/Photos/DSC00001.JPG"])).index.photos.count == 1)
    }

    @Test func aLongLookCanBeCancelled() async throws {
        let fs = Self.trip((1 ... 500).map { "F\($0)/DSC00001.JPG" })
        let started = Mutex(false)
        let task = Task { try await Indexer.index(Self.root, using: fs, ask: { _ in .withSubfolders }, looking: { _, _, own in
            started.withLock { $0 = true }
            #expect(own == 0)
            withUnsafeCurrentTask { $0?.cancel() }
        }) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(started.withLock { $0 } && fs.counts.listings < 100 && fs.counts.reads.isEmpty)
    }

    /// Saved between the first listing and the claim: seen.
    @Test func whatIsSavedWhileOpeningIsSeen() async throws {
        let fs = Self.trip(["A/DSC00001.JPG"])
        let index = try await Self.open(fs, willRead: { _ in fs.add("/trip/A/DSC00001.xmp", data: Data("x".utf8)) }).index
        #expect(index.photos[0].photo.sidecar != nil)
    }

    @Test func anotherDriveInsideIsLeftOut() async throws {
        let fs = Self.trip(["A/DSC00001.JPG", "Drive/DSC00001.JPG", "Drive/Deeper/DSC00001.JPG"])
        fs.setVolume(VolumeIdentity(kind: .volumeUUID, value: "OTHER"), for: "/trip/Drive")
        let index = try await Self.open(fs).index
        #expect(index.photos.map(\.id) == ["A/dsc00001"] && index.tree?.otherVolumes == 1)
    }

    /// The real file system says what's a folder, and never follows a link.
    @Test func localListing() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "photox-tree-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "A/B"), withIntermediateDirectories: true)
        try Data([1]).write(to: dir.appending(path: "A/B/DSC00001.JPG"))
        try FileManager.default.createSymbolicLink(at: dir.appending(path: "A/Loop"), withDestinationURL: dir)
        let listing = try LocalFileSystem().listing(in: dir.appending(path: "A"))
        #expect(Set(listing.names) == ["B", "Loop"] && listing.folders == ["B"] && listing.device != nil)
        let index = try await Indexer.index(dir, using: LocalFileSystem(), ask: { _ in .cancel })
        #expect(index.photos.map(\.id) == ["A/B/dsc00001"])
    }

    /// Dividers: one per folder, one per card inside a folder of others.
    @Test func groups() async throws {
        func groups(_ files: [String]) async throws -> [String] {
            FolderGroup.groups(of: try await Self.open(Self.trip(files)).index).map { "\($0.id)|\($0.title)|\($0.count)" }
        }
        #expect(try await groups(["DSC00001.JPG", "Day 2/Sunset/DSC00001.JPG", "Day 2/DSC00002.JPG", "Day 2/DSC00003.JPG"])
            == ["||1", "Day 2|Day 2|2", "Day 2/Sunset|Day 2 › Sunset|1"])
        #expect(try await groups(["A/DCIM/100MSDCF/DSC00001.JPG", "A/DCIM/101MSDCF/DSC00001.JPG", "B/DCIM/100MSDCF/DSC00001.JPG"]) == ["A|A|2", "B|B|1"])
        #expect(try await groups(["DCIM/100APPLE/IMG_0001.JPG", "DCIM/101APPLE/IMG_0001.JPG"]) == ["DCIM/100APPLE|100APPLE|1", "DCIM/101APPLE|101APPLE|1"])
        #expect(try await groups(["DCIM/100MSDCF/DSC00001.JPG", "DCIM/101MSDCF/DSC00001.JPG"]) == ["DCIM/100MSDCF|100MSDCF|1", "DCIM/101MSDCF|101MSDCF|1"])
        #expect(try await groups(["DSC00001.JPG"]) == [])
        // Other folders' photos never come between a card's.
        #expect(try await groups(["A/DCIM/100MSDCF/DSC00001.JPG", "A/DCIM/100MSDCF/edits/DSC00001.JPG", "A/DCIM/101MSDCF/DSC00001.JPG"])
            == ["A|A|2", "A/DCIM/100MSDCF/edits|A › 100MSDCF › edits|1"])
        #expect(try await groups(["A/DSC00001.JPG", "A/Backup/DSC00001.JPG", "A/DCIM/100MSDCF/DSC00001.JPG"]) == ["A|A|2", "A/Backup|A › Backup|1"])
        #expect(FolderGroup.title("DCIM") == "DCIM")
    }

    @Test func shownNames() {
        let names = ShootNames(folders: ["", "Day 1/Cam A", "Day 2/Cam A", "Day 2/Sunset", "X/DCIM/100MSDCF", "Y/DCIM/100MSDCF"])
        #expect(["", "Day 1/Cam A", "Day 2/Cam A", "Day 2/Sunset", "X/DCIM/100MSDCF", "Y/DCIM/100MSDCF"].map { names.name("DSC1", in: $0) }
            == ["DSC1", "Day 1/Cam A/DSC1", "Day 2/Cam A/DSC1", "Sunset/DSC1", "X/100MSDCF/DSC1", "Y/100MSDCF/DSC1"])
        let bare = ShootNames(folders: ["A", "A/DCIM"])
        #expect(bare.name("DSC1", in: "A") != bare.name("DSC1", in: "A/DCIM"))
        // A folder and one of the same name inside another.
        let same = ShootNames(folders: ["Sunset", "Day 1/Sunset"])
        #expect(same.name("DSC1", in: "Sunset") == "Sunset/DSC1" && same.name("DSC1", in: "Day 1/Sunset") == "Day 1/Sunset/DSC1")
    }
}

/// `Day 2` holds `Up`, a link to the root, shown as a folder.
private final class LoopingFileSystem: FileSystem {
    let base: MemoryFileSystem
    /// Folders below this one don't answer.
    let silentBelow: String?
    init(_ base: MemoryFileSystem, silentBelow: String? = nil) { (self.base, self.silentBelow) = (base, silentBelow) }
    private func real(_ url: URL) -> URL {
        URL(filePath: url.path.replacingOccurrences(of: "/Day 2/Up", with: ""), directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
    }
    func names(in folder: URL) throws(FileSystemError) -> [String] { try listing(in: folder).names }
    func listing(in folder: URL) throws(FileSystemError) -> FolderListing {
        if let silentBelow, folder.path.hasPrefix(silentBelow) { throw FileSystemError(.list, name: folder.lastPathComponent, code: ETIMEDOUT) }
        var listing = try base.listing(in: real(folder))
        if real(folder).lastPathComponent == "Day 2" {
            listing.names.append("Up")
            listing.folders.insert("Up")
        }
        return listing
    }
    func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: real(file)) }
    func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data { try base.read(real(file), offset: offset, length: length) }
}
