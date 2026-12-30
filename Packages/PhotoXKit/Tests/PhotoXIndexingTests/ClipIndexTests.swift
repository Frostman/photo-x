import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXSidecar
import PhotoXTestSupport
import Testing
@testable import PhotoXIndexing

/// Opening a folder of video clips: the camera's `M4ROOT`, or all files
/// side by side.
struct ClipIndexTests {
    static let root = URL(filePath: "/card/", directoryHint: .isDirectory)

    /// Two clips, the second with a proxy.
    static func camera(at base: String = "/card/", clip: String = "CLIP") -> MemoryFileSystem {
        let fs = MemoryFileSystem()
        for n in 1 ... 2 {
            let made = SyntheticClip(material: n)
            fs.add("\(base)\(clip)/C000\(n).MP4", data: made.mp4)
            fs.add("\(base)\(clip)/C000\(n)M01.XML", data: made.xml)
            fs.add("\(base)THMBNL/C000\(n)T01.JPG", data: SyntheticClip.thumbnail())
        }
        fs.add("\(base)SUB/C0002S03.MP4", data: SyntheticClip(material: 2).mp4)
        fs.add("\(base)MEDIAPRO.XML", data: Data("<MediaProfile/>".utf8))
        return fs
    }

    @Test(arguments: [("/card/", ""), ("/card/M4ROOT/", "M4ROOT/"), ("/card/PRIVATE/M4ROOT/", "PRIVATE/M4ROOT/")])
    func opensTheCamerasFolders(base: String, prefix: String) async throws {
        let fs = Self.camera(at: base)
        fs.add("\(base)CLIP/C0001.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.map(\.photo.stem) == ["C0001", "C0002"])
        let (a, b) = (index.photos[0], index.photos[1])
        #expect(a.id == "\(prefix)CLIP/c0001" && a.photo.folder == "\(prefix)CLIP")
        #expect(a.score.rating.stars == 3 && b.score == .none)
        #expect(b.photo.sidecarURL(in: Self.root).path == "\(base)CLIP/C0002.xmp")
        #expect(a.photo.clip?.proxy == nil && b.photo.clip?.proxy?.folder == "\(prefix)SUB")
        #expect(a.thumbnail?.starts(with: [0xFF, 0xD8]) == true)
        #expect(a.clip?.duration ?? 0 > 2 && a.metadata?.exposure.iso == 400 && a.problem == nil && !a.unidentified)
        #expect(a.photo.mainFile?.fingerprint.size == Int64(SyntheticClip(material: 1).mp4.count))
        #expect(fs.counts.reads["MEDIAPRO.XML"] == nil)
        #expect(index.otherFiles == 0)
    }

    @Test func opensAMergedFolder() async throws {
        let fs = MemoryFileSystem()
        for n in 1 ... 2 {
            let made = SyntheticClip(material: n)
            fs.add("/card/C000\(n).MP4", data: made.mp4)
            fs.add("/card/c000\(n)m01.xml", data: made.xml)
            fs.add("/card/C000\(n)T01.JPG", data: SyntheticClip.thumbnail())
            fs.add("/card/C000\(n)S03.MP4", data: made.mp4)
        }
        fs.add("/card/C0002.XMP", data: Data(SidecarTestXMP.rated3.utf8))
        fs.add("/card/DSC00001.HIF", data: Data(repeating: 0, count: 32))
        fs.add("/card/notes.txt", data: Data())
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.map(\.id) == ["c0001", "c0002", "dsc00001"], "a photo beside them shows too")
        #expect(index.card == nil && index.tree == nil && FolderGroup.groups(of: index).isEmpty)
        #expect(index.photos[1].photo.sidecarName == "C0002.XMP" && index.photos[1].score.rating.stars == 3)
        #expect(index.photos.prefix(2).allSatisfy { $0.photo.clip?.proxy != nil && $0.photo.clip?.thumbnail != nil && $0.photo.clip?.info != nil })
        #expect(index.otherFiles == 1)
        let contents = ShootContents(index)
        #expect(contents.clips == 2 && contents.clipSeconds > 4)
    }

    /// Only the clips' own folder was copied, or picked: they still open.
    @Test func opensClipsWithoutTheirSideFiles() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/clip/C0001.MP4", data: SyntheticClip(material: 1).mp4)
        for (root, id) in [("/card/", "clip/c0001"), ("/card/clip/", "c0001")] {
            let index = try await Indexer.index(URL(filePath: root, directoryHint: .isDirectory), using: fs)
            #expect(index.photos.map(\.id) == [id])
            #expect(index.photos[0].thumbnail == nil && index.photos[0].metadata?.captureTime != nil && index.photos[0].problem == nil)
        }
    }

    /// Two cards' files merged into one folder: a proxy or thumbnail that is
    /// another clip's isn't used.
    @Test func anotherClipsProxyAndThumbnailArentUsed() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/C0001.MP4", data: SyntheticClip(material: 1).mp4)
        fs.add("/card/C0001S03.MP4", data: SyntheticClip(material: 9).mp4)
        fs.add("/card/C0001T01.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:04:06-08:00"))
        let photo = try #require(try await Indexer.index(Self.root, using: fs).photos.first)
        #expect(photo.photo.clip?.proxy == nil && photo.photo.clip?.thumbnail == nil && photo.thumbnail == nil)
        #expect(Set(photo.photo.ignored.map(\.name)) == ["C0001S03.MP4", "C0001T01.JPG"])
    }

    @Test func aProxyWithoutItsClipIsAClipOnlyInName() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/C0001S03.MP4", data: SyntheticClip(material: 1).mp4)
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.map(\.photo.stem) == ["C0001S03"], "its clip isn't there: it's all there is to watch")
    }

    /// They'd share one sidecar: the photo is shown, the clip isn't.
    @Test func aClipWithAPhotosNameIsAnotherFile() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/A.MP4", data: SyntheticClip(material: 1).mp4)
        fs.add("/card/A.HIF", data: Data(repeating: 0, count: 8))
        fs.add("/card/A.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        let index = try await Indexer.index(Self.root, using: fs)
        #expect(index.photos.count == 1 && index.photos[0].photo.clip == nil && index.photos[0].score.rating.stars == 3)
        #expect(index.hiddenVideos == 1)
        #expect(index.otherFiles == 1)
    }

    @Test func aDamagedClipIsShownButUnidentified() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/C0001.MP4", data: Data(repeating: 1, count: 500))
        let photo = try #require(try await Indexer.index(Self.root, using: fs).photos.first)
        #expect(photo.problem != nil && photo.unidentified && photo.clip == nil)
    }

    /// A folder's own photos are what's opened, not the videos in folders
    /// inside it (the app asks about those).
    @Test func aFoldersOwnPhotosComeFirst() async throws {
        let fs = Self.camera()
        fs.add("/card/DSC00001.HIF", data: Data(repeating: 0, count: 8))
        #expect(try await Indexer.index(Self.root, using: fs).photos.map(\.id) == ["dsc00001"])
    }

    /// A folder called Clip that isn't a camera's.
    @Test func aFolderOnlyCalledClip() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/Clip/DSC00001.HIF", data: Data(repeating: 0, count: 8))
        await #expect(throws: IndexError.noPhotos) { _ = try await Indexer.index(Self.root, using: fs) }
        #expect(try await Indexer.index(Self.root, using: fs, ask: { _ in .cancel }).tree?.folders == ["Clip"])
    }

    /// Photos and clips are in the order they were taken, in real time: the
    /// camera's clock can change its time zone between them.
    @Test func photosAndClipsByTime() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/DSC1.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:00:00-08:00"))
        fs.add("/card/C0001.MP4", data: SyntheticClip(material: 1, created: "2026-01-02T03:01:00-08:00").mp4)
        fs.add("/card/DSC2.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:02:00-08:00"))
        fs.add("/card/C0002.MP4", data: SyntheticClip(material: 2, created: "2026-01-02T12:03:00+01:00").mp4)
        fs.add("/card/DSC3.JPG", data: Data([1]))   // no time: after the one before it by name
        fs.add("/card/DSC4.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:04:00-08:00"))
        let ids = try await Indexer.index(Self.root, using: fs).photos.map(\.id)
        #expect(ids == ["dsc1", "c0001", "dsc2", "dsc3", "c0002", "dsc4"])
        // One kind alone: by name, as ever.
        for n in 1 ... 2 { fs.delete("/card/C000\(n).MP4") }
        #expect(try await Indexer.index(Self.root, using: fs).photos.map(\.id) == ["dsc1", "dsc2", "dsc3", "dsc4"])
    }

    /// A clip that doesn't say when it was taken moves nothing.
    @Test func aClipWithoutATimeKeepsTheOrder() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/DSC1.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:09:00-08:00"))
        fs.add("/card/DSC2.JPG", data: SyntheticClip.thumbnail(created: "2026-01-02T03:01:00-08:00"))
        fs.add("/card/VID.MP4", data: Data([1]))
        #expect(try await Indexer.index(Self.root, using: fs).photos.map(\.id) == ["dsc1", "dsc2", "vid"])
    }

    /// Written in hundreds of pieces, as some phones do: a few reads.
    @Test func aVideoInPiecesCostsFewReads() async throws {
        func box(_ type: String, _ body: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(8 + body).bigEndian, Array.init) + Array(type.utf8) + [UInt8](repeating: 0, count: body) }
        let fs = MemoryFileSystem()
        fs.add("/card/VID.MP4", data: Data(box("ftyp", 16) + box("moov", 100) + (0 ..< 300).flatMap { _ in box("moof", 100) + box("mdat", 9000) }))
        _ = try await Indexer.index(Self.root, using: fs)
        #expect(fs.counts.reads["VID.MP4"] ?? 0 <= 6, "\(fs.counts.reads)")
    }

    /// A clip that starts during a burst, or a clock set back in the middle
    /// of one, never splits it.
    @Test func aBurstStaysTogether() {
        func item(_ stem: String, _ second: Int, burst: Int? = nil) -> IndexedPhoto {
            let isClip = stem.hasPrefix("C")
            let file = PhotoFile(fingerprint: FileFingerprint(name: stem, size: 1, modificationTimeNanos: 1), role: isClip ? .video : .compressed)
            var metadata = PhotoMetadata()
            metadata.captureTime = CaptureTime(year: 2026, month: 1, day: 2, hour: 3, minute: 0, second: second)
            if let burst {
                var sony = SonyMakerNote()
                (sony.releaseMode, sony.sequenceNumber, sony.sequenceFileIndex) = (2, burst, burst)
                metadata.sony = sony
            }
            return IndexedPhoto(photo: isClip ? Photo(stem: stem, clip: Clip(main: file)) : Photo(stem: stem, compressed: file),
                                metadata: metadata, thumbnail: nil, embeddedJPEGs: [], sidecar: .none, problem: nil)
        }
        let files = [item("C1", 2), item("C2", 9), item("D1", 1, burst: 1), item("D2", 2, burst: 2), item("D3", 3, burst: 3), item("D4", 8)]
        let sorted = CaptureOrder.sorted(files)
        #expect(sorted.map(\.photo.stem) == ["D1", "D2", "D3", "C1", "D4", "C2"])
        #expect(Bursts(sorted).ranges == [0 ..< 3])
    }

    /// A merged folder opened the usual way: the clips' thumbnails aren't photos.
    @Test func aClipsThumbnailIsntAPhoto() {
        func names(_ list: [String]) -> [String] {
            PhotoGrouping.photos(from: list.map { FileFingerprint(name: $0, size: 1, modificationTimeNanos: 1) }).map(\.stem)
        }
        #expect(names(["C0001.MP4", "C0001T01.JPG", "DSC1.JPG"]) == ["DSC1"])
        #expect(names(["C0001T01.JPG", "DSC1.JPG"]) == ["C0001T01", "DSC1"], "its clip isn't there")
    }

    /// The folders are known before any sidecar is read, and an error stops there.
    @Test func saysWhereTheSidecarsAreBeforeReadingThem() async throws {
        let fs = Self.camera()
        fs.add("/card/CLIP/C0001.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        struct Stop: Error {}
        await #expect(throws: Stop.self) {
            _ = try await Indexer.index(Self.root, using: fs, willRead: { folders in
                #expect(folders == ["CLIP"] && fs.counts.reads["C0001.xmp"] == nil)
                throw Stop()
            })
        }
        #expect(fs.counts.reads.isEmpty)
        #expect(try await Indexer.index(Self.root, using: fs).sidecarFolders == ["CLIP"])
    }

    /// A sidecar saved between the listing and `willRead` is read.
    @Test func aSidecarSavedMeanwhileIsSeen() async throws {
        let fs = Self.camera()
        let index = try await Indexer.index(Self.root, using: fs, willRead: { _ in
            fs.add("/card/CLIP/C0001.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        })
        #expect(index.photos.first { $0.photo.stem == "C0001" }?.score.rating.stars == 3)
    }

    /// A video that isn't shown (it has a photo's name, or is a proxy) says
    /// whose sidecar name it has.
    @Test func whatIsntShownIsSaid() async throws {
        let fs = MemoryFileSystem()
        for name in ["DSC1.JPG", "C0001.MP4", "c0002.mp4", "C0002.XMP", "DSC1.MP4", "note.txt"] { fs.add("/mixed/\(name)", data: Data([1])) }
        let folder = URL(filePath: "/mixed/", directoryHint: .isDirectory)
        #expect(try await Indexer.index(folder, using: fs).notShown == ["": []], "one with a photo's name is the photo's")
        fs.add("/mixed/C0001S03.MP4", data: Data([1]))
        #expect(try await Indexer.index(folder, using: fs).notShown == ["": ["c0001s03.xmp"]])
    }

    @Test func fileNames() {
        #expect(ClipFileName("C0026.MP4") == .video(stem: "C0026"))
        #expect(ClipFileName("Trip_0026T01.jpg") == .thumbnail(clip: "Trip_0026"))
        #expect(ClipFileName("C0026M01.XML") == .info(clip: "C0026"))
        #expect(ClipFileName("DSC00001.JPG") == nil && ClipFileName("MEDIAPRO.XML") == nil && ClipFileName("T01.JPG") == nil)
        #expect(ClipFileName.proxied(by: "C0026S03") == "C0026" && ClipFileName.proxied(by: "C0026") == nil)
    }
}
