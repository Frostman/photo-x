import Foundation
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport
import Testing
@testable import PhotoXImaging

struct ImageLoaderTests {
    static let folder = URL(fileURLWithPath: "/card/DCIM/100MSDCF")

    static func photo(raw: Bool, compressed: Bool) -> Photo {
        var photo = Photo(stem: "DSC00001")
        if raw { photo.raw = PhotoFile(fingerprint: FileFingerprint(name: "DSC00001.ARW", size: 0, modificationTimeNanos: 0), role: .raw) }
        if compressed { photo.compressed = PhotoFile(fingerprint: FileFingerprint(name: "DSC00001.HIF", size: 0, modificationTimeNanos: 0), role: .compressed) }
        return photo
    }

    @Test func picksTheHIFOrALoneRAWsLargestEmbeddedJPEG() {
        let ranges: [Range<Int64>] = [100 ..< 200, 1000 ..< 5000]
        let pair = ImageLoader.source(of: Self.photo(raw: true, compressed: true), embeddedJPEGs: ranges)
        #expect(pair?.file.name == "DSC00001.HIF")
        #expect(pair?.range == nil)
        let lone = ImageLoader.source(of: Self.photo(raw: true, compressed: false), embeddedJPEGs: ranges)
        #expect(lone?.file.name == "DSC00001.ARW")
        #expect(lone?.range == 1000 ..< 5000)
        #expect(ImageLoader.source(of: Self.photo(raw: true, compressed: false), embeddedJPEGs: [])?.range == nil)
        #expect(ImageLoader.source(of: Self.photo(raw: false, compressed: false), embeddedJPEGs: ranges) == nil)
    }

    @Test func loadsTheHIFWholeAndOnlyTheRAWsJPEGBytes() throws {
        let jpeg = try ImageDecoderTests.jpeg(width: 300, height: 200)
        let fs = MemoryFileSystem()
        fs.add(Self.folder.appending(path: "DSC00001.HIF").path, data: jpeg)
        let image = try ImageLoader.load(Self.photo(raw: true, compressed: true), embeddedJPEGs: [], orientation: .up, in: Self.folder,
                                         using: fs, maxPixelSize: 150)
        #expect(max(image.width, image.height) == 150)

        let fs2 = MemoryFileSystem()
        let padded = Data(repeating: 0, count: 4096) + jpeg + Data(repeating: 0, count: 4096)
        fs2.add(Self.folder.appending(path: "DSC00001.ARW").path, data: padded)
        let range: Range<Int64> = 4096 ..< Int64(4096 + jpeg.count)
        let full = try ImageLoader.load(Self.photo(raw: true, compressed: false), embeddedJPEGs: [range], orientation: .up,
                                        in: Self.folder, using: fs2, maxPixelSize: nil)
        #expect(full.width == 300)
        #expect(fs2.counts.bytesRead["DSC00001.ARW"] == jpeg.count)
        // `read` hands back exactly the bytes `load` decodes.
        let bytes = try ImageLoader.read(Self.photo(raw: true, compressed: false), embeddedJPEGs: [range],
                                         in: Self.folder, using: fs2)
        #expect(bytes == jpeg)
    }

    /// The photo's orientation turns only a lone ARW's embedded JPEG; a
    /// HIF/JPG goes by its own tag (none here: left as stored).
    @Test func onlyTheEmbeddedJPEGTakesThePhotosOrientation() throws {
        let jpeg = try ImageDecoderTests.jpeg(width: 300, height: 200, orientation: nil)
        let fs = MemoryFileSystem()
        fs.add(Self.folder.appending(path: "DSC00001.HIF").path, data: jpeg)
        fs.add(Self.folder.appending(path: "DSC00001.ARW").path, data: jpeg)
        let range: Range<Int64> = 0 ..< Int64(jpeg.count)
        let compressed = try ImageLoader.load(Self.photo(raw: true, compressed: true), embeddedJPEGs: [range], orientation: .left,
                                              in: Self.folder, using: fs, maxPixelSize: nil)
        #expect(compressed.width == 300 && compressed.height == 200)
        let embedded = try ImageLoader.load(Self.photo(raw: true, compressed: false), embeddedJPEGs: [range], orientation: .left,
                                            in: Self.folder, using: fs, maxPixelSize: nil)
        #expect(embedded.width == 200 && embedded.height == 300)
    }

    @Test func noImageFileIsAFailure() {
        #expect(throws: ImageDecoder.Failure.self) {
            try ImageLoader.load(Self.photo(raw: false, compressed: false), embeddedJPEGs: [], orientation: .up, in: Self.folder,
                                 using: MemoryFileSystem(), maxPixelSize: nil)
        }
    }
}
