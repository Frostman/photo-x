import CoreGraphics
import Foundation
import ImageIO
@testable import PhotoXDemo
import PhotoXFiles
import PhotoXImaging
import PhotoXIndexing
import PhotoXMetadata
import PhotoXModel
import PhotoXOverlay
import PhotoXSidecar
import Testing

/// The generated demo shoot, read back through the same code that reads a
/// real card: grouping, the native metadata reader, burst detection, the AF
/// overlay and both decoders. Each test makes a small shoot in the temp
/// folder and removes it.
struct DemoShootTests {
    static let width = 600, height = 400

    static func withShoot(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXDemoTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try DemoShoot.write(into: url, width: width, height: height)
        try body(url)
    }

    static func header(_ frame: DemoFrame, in folder: URL) throws -> PhotoHeader {
        try #require(try MetadataReader.header(folder.appending(path: frame.stem + ".JPG"), using: LocalFileSystem()))
    }

    @Test func everyPhotoIsAJPGAndSomeHaveARAW() throws {
        try Self.withShoot { folder in
            let fs = LocalFileSystem()
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            let prints = try names.map { try fs.fingerprint(of: folder.appending(path: $0)) }
            let photos = PhotoGrouping.photos(from: prints, dngIsRAW: true)
            #expect(photos.count == DemoShoot.photoCount)
            #expect(photos.allSatisfy { $0.compressed?.name.hasSuffix(".JPG") == true && $0.ignored.isEmpty })
            let withRAW = photos.filter { $0.raw != nil }.map(\.stem)
            #expect(withRAW == DemoShoot.frames.filter(\.hasRAW).map(\.stem))
            #expect(photos.compactMap(\.raw).allSatisfy { $0.name.hasSuffix(".DNG") })
            let scored = DemoShoot.frames.filter { $0.score != nil }
            #expect(photos.filter { $0.sidecar != nil }.map(\.stem) == scored.map(\.stem))
            #expect(names.count == DemoShoot.photoCount + withRAW.count + scored.count, "nothing but JPGs, DNGs and sidecars")
            #expect(names.count == DemoShoot.fileCount)
            // Without the demo's flag a DNG isn't part of a photo (real folders).
            #expect(PhotoGrouping.photos(from: prints).allSatisfy { $0.raw == nil })
        }
    }

    @Test func theMetadataReadsLikeACamerasJPG() throws {
        try Self.withShoot { folder in
            for frame in DemoShoot.frames {
                let header = try Self.header(frame, in: folder)
                let m = header.metadata
                #expect(m.make == "SONY" && m.model == "ILCE-1M2")
                #expect(m.pixelSize == PixelSize(width: Self.width, height: Self.height))
                #expect(m.displayOrientation == .up)
                #expect(m.lensModel == frame.scene.exposure.lens)
                #expect(m.exposure.iso == frame.scene.exposure.iso)
                let time = try #require(m.captureTime)
                #expect(String(format: "2026:12:05 %02d:%02d:%02d", time.hour, time.minute, time.second) == frame.dateTime)
                #expect(m.sony?.releaseMode == (frame.burstIndex == nil ? 0 : 2))
                #expect(m.sony?.sequenceFileIndex == (frame.burstIndex ?? 0))
                // The grid's thumbnail: Sony's 160×120, bands cropped to the photo's 3:2.
                let thumb = try #require(header.thumbnail.flatMap(ThumbnailBands.decode))
                #expect(thumb.width == 160 && thumb.height == 120)
                let cropped = ThumbnailBands.cropped(thumb, photoSize: m.pixelSize)
                #expect(cropped.width == 160 && (105 ... 107).contains(cropped.height), "\(frame.stem): \(cropped.width)×\(cropped.height)")
            }
        }
    }

    @Test func theBurstsAreFoundAsPlanned() throws {
        try Self.withShoot { folder in
            let frames = try DemoShoot.frames.map { BurstDetector.Frame(try Self.header($0, in: folder).metadata) }
            var planned: [Range<Int>] = []
            for (i, frame) in DemoShoot.frames.enumerated() where frame.burstIndex != nil {
                if frame.burstIndex == 0 { planned.append(i ..< i + 1) } else { planned[planned.count - 1] = planned[planned.count - 1].lowerBound ..< i + 1 }
            }
            #expect(BurstDetector.bursts(frames) == planned)
            #expect(planned.map(\.count) == [3, 4, 6, 5])
            // The tour's "Reject 3 other frames": the bird's burst of four, all with RAW.
            let bird = try #require(planned.first { $0.count == 4 })
            #expect(DemoShoot.frames[bird].allSatisfy { if case .bird = $0.scene { $0.hasRAW } else { false } })
        }
    }

    @Test func theAFOverlaySitsOnTheSubject() throws {
        try Self.withShoot { folder in
            for frame in DemoShoot.frames {
                let overlay = try #require(AFOverlay(metadata: try Self.header(frame, in: folder).metadata), "\(frame.stem)")
                let box = try #require(overlay.focusFrame)
                #expect(abs(box.x + box.width / 2 - frame.focus.x) < 0.01 && abs(box.y + box.height / 2 - frame.focus.y) < 0.01, "\(frame.stem)")
                // The camera's look: a small frame (2% of the width) and its points
                // a tight block on the subject, on the 18 × 20 point grid.
                #expect(abs(box.width - 189.0 / 8640) < 0.002, "\(frame.stem): frame \(box.width)")
                #expect(overlay.points.count == frame.focus.points)
                #expect(overlay.points.allSatisfy { abs($0.x - frame.focus.x) < 0.075 && abs($0.y - frame.focus.y) < 0.1 }, "\(frame.stem)")
                let xs = Set(overlay.points.map { Int(($0.x * 640).rounded()) }), ys = Set(overlay.points.map { Int(($0.y * 480).rounded()) })
                #expect(xs.allSatisfy { ($0 - 14) % 18 == 0 } && ys.allSatisfy { ($0 - 240) % 20 == 0 }, "\(frame.stem): \(xs) \(ys)")
            }
        }
    }

    @Test func theJPGsDecodeAtFullSize() throws {
        try Self.withShoot { folder in
            for frame in DemoShoot.frames {
                let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: frame.stem + ".JPG") as CFURL, nil))
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                #expect(image.width == Self.width && image.height == Self.height)
            }
        }
    }

    @Test func theRAWsDecodeThroughTheRAWPipeline() throws {
        try Self.withShoot { folder in
            let fs = LocalFileSystem()
            for frame in DemoShoot.frames where frame.hasRAW {
                let photo = Photo(stem: frame.stem, raw: PhotoFile(fingerprint: try fs.fingerprint(of: folder.appending(path: frame.stem + ".DNG")), role: .raw))
                #expect(ImageLoader.canDecodeRAW(photo, cameraModel: "not a known body"), "a DNG describes itself")
                let image = try ImageLoader.loadRAW(photo, in: folder, using: fs, maxPixelSize: nil)
                #expect(image.width == Self.width && image.height == Self.height)
            }
        }
    }

    /// The sunset's RAW: colours in the right channels (a wrong Bayer order
    /// or nibble packing would swap or smear them) and the sun's disc kept,
    /// brighter than the glow beside it, where the JPG is white throughout.
    @Test func theSunsetRAWKeepsTheSun() throws {
        try Self.withShoot { folder in
            let fs = LocalFileSystem()
            let frame = try #require(DemoShoot.frames.first { if case .boat = $0.scene { $0.hasRAW } else { false } })
            let photo = Photo(stem: frame.stem, raw: PhotoFile(fingerprint: try fs.fingerprint(of: folder.appending(path: frame.stem + ".DNG")), role: .raw))
            let raw = try ImageLoader.loadRAW(photo, in: folder, using: fs, maxPixelSize: nil)
            let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: frame.stem + ".JPG") as CFURL, nil))
            let jpg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            // Design units (300×200) → pixels.
            func at(_ image: CGImage, _ x: Double, _ y: Double) -> (r: Int, g: Int, b: Int) {
                pixel(image, x: Int(x / 300 * Double(Self.width)), y: Int(y / 200 * Double(Self.height)))
            }
            let water = at(raw, 60, 185), sky = at(raw, 60, 60)
            #expect(water.b > water.r, "the sea is blue: \(water)")
            #expect(sky.r > sky.b, "the sunset sky is orange: \(sky)")
            let sun = at(raw, 210, 112), glow = at(raw, 210 - 22, 112)
            #expect(sun.r + sun.g + sun.b > glow.r + glow.g + glow.b + 30, "the RAW keeps the disc: sun \(sun), glow \(glow)")
            let jpgSun = at(jpg, 210, 112), jpgGlow = at(jpg, 210 - 22, 112)
            #expect(jpgSun.r > 245 && jpgGlow.r > 245 && jpgGlow.g > 230, "the JPG clips around the sun: \(jpgSun), \(jpgGlow)")
        }
    }

    @Test func itWritesOnlyIntoTheAppsOwnStorage() {
        #expect(DemoShoot.isInAppStorage(FileManager.default.temporaryDirectory.appending(path: "x")))
        #expect(DemoShoot.isInAppStorage(URL.applicationSupportDirectory.appending(path: "Demo/x")))
        #expect(!DemoShoot.isInAppStorage(URL(filePath: "/Volumes/CARD/DCIM/100MSDCF")))
        #expect(!DemoShoot.isInAppStorage(URL.documentsDirectory.appending(path: "x")))
        #expect(!DemoShoot.isInAppStorage(FileManager.default.temporaryDirectory.appending(path: "../elsewhere")))
        // A device's /private/var and /var spellings of one place agree,
        // whether the folder exists yet or not.
        let temp = DemoShoot.canonicalPath(FileManager.default.temporaryDirectory)
        #expect(DemoShoot.isInAppStorage(URL(filePath: "/private" + temp + "/not-made-yet/x")) || !temp.hasPrefix("/var/"))
        #expect(DemoShoot.canonicalPath(URL(filePath: "/private/var/mobile/x")) == "/var/mobile/x")
        #expect(DemoShoot.canonicalPath(URL(filePath: "/var/mobile/x")) == "/var/mobile/x")
        #expect(DemoShoot.canonicalPath(URL(filePath: "/Volumes/CARD/x")) == "/Volumes/CARD/x")
        #expect(throws: DemoShoot.Failure.self) { try DemoShoot.write(into: URL(filePath: "/Volumes/CARD/demo")) }
    }

    @Test func itNeverWritesIntoAnExistingFolder() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "PhotoXDemoTests-existing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: DemoShoot.Failure.self) { try DemoShoot.write(into: url) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
    }

    @Test func theSpliceLeavesOneEXIFSegmentFirst() throws {
        try Self.withShoot { folder in
            let jpg = [UInt8](try Data(contentsOf: folder.appending(path: DemoShoot.frames[0].stem + ".JPG")))
            #expect(Array(jpg[0 ..< 4]) == [0xFF, 0xD8, 0xFF, 0xE1])
            #expect(Array(jpg[6 ..< 12]) == Array("Exif".utf8) + [0, 0])
            var i = 2, exifSegments = 0
            while i + 4 <= jpg.count, jpg[i] == 0xFF, jpg[i + 1] != 0xDA {
                if jpg[i + 1] == 0xE1, Array(jpg[(i + 4) ..< (i + 10)]) == Array("Exif".utf8) + [0, 0] { exifSegments += 1 }
                #expect(jpg[i + 1] != 0xE0, "no JFIF segment")
                i += 2 + (Int(jpg[i + 2]) << 8 | Int(jpg[i + 3]))
            }
            #expect(exifSegments == 1)
        }
    }

    /// The morning starts half culled: sidecars as the app writes them,
    /// read back as the planned scores; the burst the tour uses is unrated.
    @Test func someScoresAreThereFromTheStart() throws {
        try Self.withShoot { folder in
            for frame in DemoShoot.frames {
                let url = folder.appending(path: frame.stem + ".xmp")
                guard let score = frame.score else {
                    #expect(!FileManager.default.fileExists(atPath: url.path), "\(frame.stem) starts unrated")
                    continue
                }
                let fields = try SidecarEditor.read(try Data(contentsOf: url))
                #expect(fields == SidecarFields(score), "\(frame.stem)")
            }
            let scores = DemoShoot.frames.compactMap(\.score)
            #expect(scores.contains { $0.isRejected } && scores.contains { $0.rating.stars == 5 } && scores.contains { $0.label != nil })
            #expect(DemoShoot.frames.filter { $0.burstIndex != nil && $0.scene.isBird }.allSatisfy { $0.score == nil })
        }
    }

    @Test func noTwoPhotosAreTheSame() {
        let scenes = DemoShoot.frames.map(\.scene)
        for (i, a) in scenes.enumerated() {
            #expect(!scenes[(i + 1)...].contains(a), "\(DemoShoot.frames[i].stem) is drawn twice")
        }
    }

    @Test func anARWWinsOverADNGOfTheSameStem() {
        let prints = ["X.DNG", "X.ARW", "X.JPG"].map { FileFingerprint(name: $0, size: 0, modificationTimeNanos: 0) }
        let photo = PhotoGrouping.photos(from: prints, dngIsRAW: true).first
        #expect(photo?.raw?.name == "X.ARW")
        #expect(photo?.ignored.map(\.name) == ["X.DNG"])
    }
}

/// One pixel of `image` as 8-bit sRGB (redrawn, so any source format works).
private func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    var px = [UInt8](repeating: 0, count: 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let g = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return (0, 0, 0) }
    g.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return (Int(px[0]), Int(px[1]), Int(px[2]))
}

extension DemoScene {
    var isBird: Bool { if case .bird = self { true } else { false } }
}
