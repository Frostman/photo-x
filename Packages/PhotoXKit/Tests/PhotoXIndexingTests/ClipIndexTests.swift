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
        let index = try await Indexer.index(Self.root, using: fs, clips: true)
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
        let index = try await Indexer.index(Self.root, using: fs, clips: true)
        #expect(index.photos.map(\.id) == ["c0001", "c0002", "dsc00001"], "a photo beside them shows too")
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
            let index = try await Indexer.index(URL(filePath: root, directoryHint: .isDirectory), using: fs, clips: true)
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
        let photo = try #require(try await Indexer.index(Self.root, using: fs, clips: true).photos.first)
        #expect(photo.photo.clip?.proxy == nil && photo.photo.clip?.thumbnail == nil && photo.thumbnail == nil)
        #expect(Set(photo.photo.ignored.map(\.name)) == ["C0001S03.MP4", "C0001T01.JPG"])
    }

    @Test func aProxyWithoutItsClipIsAClipOnlyInName() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/C0001S03.MP4", data: SyntheticClip(material: 1).mp4)
        let index = try await Indexer.index(Self.root, using: fs, clips: true)
        #expect(index.photos.map(\.photo.stem) == ["C0001S03"], "its clip isn't there: it's all there is to watch")
    }

    /// They'd share one sidecar: the photo is shown, the clip isn't.
    @Test func aClipWithAPhotosNameIsAnotherFile() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/A.MP4", data: SyntheticClip(material: 1).mp4)
        fs.add("/card/A.HIF", data: Data(repeating: 0, count: 8))
        fs.add("/card/A.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        let index = try await Indexer.index(Self.root, using: fs, clips: true)
        #expect(index.photos.count == 1 && index.photos[0].photo.clip == nil && index.photos[0].score.rating.stars == 3)
        #expect(index.otherFiles == 1)
    }

    @Test func aDamagedClipIsShownButUnidentified() async throws {
        let fs = MemoryFileSystem()
        fs.add("/card/C0001.MP4", data: Data(repeating: 1, count: 500))
        let photo = try #require(try await Indexer.index(Self.root, using: fs, clips: true).photos.first)
        #expect(photo.problem != nil && photo.unidentified && photo.clip == nil)
    }

    @Test func noClipsAndNormalFoldersAreAsBefore() async throws {
        let fs = Self.camera()
        fs.add("/card/DSC00001.HIF", data: Data(repeating: 0, count: 8))
        let plain = try await Indexer.index(Self.root, using: fs)
        #expect(plain.photos.map(\.id) == ["dsc00001"], "opened as photos: no clips")
        fs.add("/photos/DSC00001.HIF", data: Data())
        await #expect(throws: IndexError.noPhotos) {
            _ = try await Indexer.index(URL(filePath: "/photos/", directoryHint: .isDirectory), using: fs, clips: true)
        }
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
            _ = try await Indexer.index(Self.root, using: fs, clips: true, willRead: { folders in
                #expect(folders == ["CLIP"] && fs.counts.reads["C0001.xmp"] == nil)
                throw Stop()
            })
        }
        #expect(fs.counts.reads.isEmpty)
        #expect(try await Indexer.index(Self.root, using: fs, clips: true).sidecarFolders == ["CLIP"])
    }

    /// A sidecar saved between the listing and `willRead` is read.
    @Test func aSidecarSavedMeanwhileIsSeen() async throws {
        let fs = Self.camera()
        let index = try await Indexer.index(Self.root, using: fs, clips: true, willRead: { _ in
            fs.add("/card/CLIP/C0001.xmp", data: Data(SidecarTestXMP.rated3.utf8))
        })
        #expect(index.photos.first { $0.photo.stem == "C0001" }?.score.rating.stars == 3)
    }

    /// Opened for its photos, a folder says which sidecars its clips have.
    @Test func photosSayWhichClipsArentShown() async throws {
        let fs = MemoryFileSystem()
        for name in ["DSC1.JPG", "C0001.MP4", "c0002.mp4", "C0002.XMP", "DSC1.MP4", "note.txt"] { fs.add("/mixed/\(name)", data: Data([1])) }
        let folder = URL(filePath: "/mixed/", directoryHint: .isDirectory)
        #expect(try await Indexer.index(folder, using: fs).notShown == ["": ["c0001.xmp", "c0002.xmp"]])
        #expect(try await Indexer.index(Self.root, using: Self.camera(), clips: true).notShown.isEmpty)
    }

    @Test func fileNames() {
        #expect(ClipFileName("C0026.MP4") == .video(stem: "C0026"))
        #expect(ClipFileName("Trip_0026T01.jpg") == .thumbnail(clip: "Trip_0026"))
        #expect(ClipFileName("C0026M01.XML") == .info(clip: "C0026"))
        #expect(ClipFileName("DSC00001.JPG") == nil && ClipFileName("MEDIAPRO.XML") == nil && ClipFileName("T01.JPG") == nil)
        #expect(ClipFileName.proxied(by: "C0026S03") == "C0026" && ClipFileName.proxied(by: "C0026") == nil)
    }
}
