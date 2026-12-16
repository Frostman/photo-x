import CoreGraphics
import Foundation
import ImageIO
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Synchronization
import Testing
import UIKit
@testable import PhotoXMobile

/// A held arrow moves faster than photos load: the viewer must not queue
/// reads for every photo it passes, only for where it lands.
@MainActor
struct ViewerLoadingTests {
    /// Reads wait until `open()`; counts them and how many ran at once.
    /// ARW reads (the viewer's once-per-launch RAW warm-up) don't wait and
    /// are counted apart.
    final class GatedFileSystem: FileSystem {
        private struct State {
            var open = false
            var running = 0
            var peak = 0
            var names: [String] = []
            var rawReads = 0
        }

        private let state = Mutex(State())
        private let base = LocalFileSystem()

        var peak: Int { state.withLock { $0.peak } }
        var names: [String] { state.withLock { $0.names } }
        var rawReads: Int { state.withLock { $0.rawReads } }

        func open() { state.withLock { $0.open = true } }

        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }

        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            if file.pathExtension.uppercased() == "ARW" {
                state.withLock { $0.rawReads += 1 }
                return try base.read(file, offset: offset, length: length)
            }
            state.withLock {
                $0.running += 1
                $0.peak = max($0.peak, $0.running)
                $0.names.append(file.lastPathComponent)
            }
            while !state.withLock({ $0.open }) { Thread.sleep(forTimeInterval: 0.005) }
            defer { state.withLock { $0.running -= 1 } }
            return try base.read(file, offset: offset, length: length)
        }
    }

    @Test func steppingPastPhotosNeverReadsThem() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 30, folderName: "PhotoXViewerLoadingTests")
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let fs = GatedFileSystem()
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[0].id, fs: fs, screenPixels: 400)

        // Held →: 20 steps, 20 ms apart, while every read is stuck.
        for _ in 0 ..< 20 {
            model.go(by: 1)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.index == 20)
        #expect(fs.peak <= ViewerModel.maxLoads)
        #expect(fs.names.count <= ViewerModel.maxLoads, "only the first loads started: \(fs.names)")
        #expect(fs.rawReads <= 1, "at most the RAW warm-up")

        fs.open()
        for _ in 0 ..< 300 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isLoading)
        // Read: the two loads under way at the start, then only where it
        // landed (photo 21 and its neighbours).
        let landed = Set([19, 20, 21].map { photos[$0].photo.compressed?.name })
        let passed = fs.names.filter { !landed.contains($0) }
        #expect(passed.count <= ViewerModel.maxLoads, "photos passed by were read: \(passed)")
        #expect(fs.names.contains(photos[20].photo.compressed?.name ?? "-"), "the photo it landed on was read")
        #expect(fs.peak <= ViewerModel.maxLoads)
    }

    /// Real JPEGs, each a different width (`100 + i` px), so the shown image
    /// tells which photo it came from.
    private func jpegFolder(count: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PhotoXViewerLoadingJPEGs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0 ..< count {
            let w = 100 + i, h = 80
            let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(CGColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let url = dir.appending(path: String(format: "DSC%05d.JPG", i + 1))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(dest))
        }
        return dir
    }

    private func settle(_ model: ViewerModel) async throws {
        for _ in 0 ..< 300 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isLoading)
    }

    /// Loads that work: the shown image is the current photo's, neighbours
    /// come from the cache, and a settled viewer reads nothing more.
    @Test func showsTheCurrentPhotoAndPrefetchesItsNeighbours() async throws {
        let dir = try jpegFolder(count: 6)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        #expect(photos.count == 6)
        let fs = GatedFileSystem()
        fs.open()
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[2].id, fs: fs, screenPixels: 400)
        try await settle(model)
        #expect(model.image?.width == 102, "photo 3 shows")
        #expect(model.problem == nil)
        let read = fs.names.count
        #expect(read == 3, "the photo and its two neighbours: \(fs.names)")

        // The next photo was prefetched: it shows at once, without a read
        // for it (only its own new neighbour is read).
        model.go(by: 1)
        #expect(model.image?.width == 103)
        try await settle(model)
        #expect(fs.names.count == read + 1, "only the new neighbour: \(fs.names)")

        // Settled: nothing more is read while it sits there.
        let settled = fs.names.count
        try await Task.sleep(for: .milliseconds(300))
        #expect(fs.names.count == settled)

        // Closed: nothing new starts.
        model.close()
        model.go(by: 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(fs.names.count == settled)
    }

    /// The viewer grew (a Duo unfolded): screen-size images are decoded
    /// again at the new size; shrinking keeps what's there.
    @Test func aLargerScreenDecodesAgainAtItsSize() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PhotoXViewerResize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0 ..< 3 {
            let ctx = try #require(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let url = dir.appending(path: String(format: "DSC%05d.JPG", i + 1))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(dest))
        }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let fs = GatedFileSystem()
        fs.open()
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[1].id, fs: fs, screenPixels: 400)
        try await settle(model)
        #expect(model.image?.width == 400)
        model.screenChanged(pixels: 380)
        try await settle(model)
        #expect(model.image?.width == 400, "smaller: kept")
        model.screenChanged(pixels: 800)
        try await settle(model)
        #expect(model.image?.width == 800, "larger: decoded again")
        model.close()
    }

    /// The viewer grew while a photo was still decoding at the old size:
    /// that decode is shown meanwhile, then the photo is decoded again at
    /// the new size.
    @Test func aLargerScreenWhileDecodingDecodesAgain() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PhotoXViewerResize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0 ..< 3 {
            let ctx = try #require(CGContext(data: nil, width: 1000, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let url = dir.appending(path: String(format: "DSC%05d.JPG", i + 1))
            let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
            #expect(CGImageDestinationFinalize(dest))
        }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let fs = GatedFileSystem()
        defer { fs.open() }
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[1].id, fs: fs, screenPixels: 400)
        let name = try #require(photos[1].photo.compressed?.name)
        for _ in 0 ..< 300 where !fs.names.contains(name) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fs.names.contains(name), "its read at 400 is under way")
        model.screenChanged(pixels: 800)
        fs.open()
        try await settle(model)
        #expect(model.image?.width == 800, "decoded again at the new size")
        model.close()
    }

    /// A closed viewer isn't kept by a read that hangs (a dropped share):
    /// its decoded images go with it.
    @Test func aHungReadDoesntKeepAClosedViewer() async throws {
        let dir = try jpegFolder(count: 3)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let fs = GatedFileSystem()
        defer { fs.open() }
        var model: ViewerModel? = ViewerModel(folder: dir, photos: photos, startAt: photos[1].id, fs: fs, screenPixels: 400)
        weak let closed = model
        for _ in 0 ..< 300 where fs.names.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!fs.names.isEmpty, "a read is under way, and stuck")
        model?.close()
        model = nil
        #expect(closed == nil, "the closed viewer is let go while its read hangs")
    }

    /// iOS's memory warning drops the neighbours but keeps the photo on
    /// screen; they're read again only after the next step.
    @Test func aMemoryWarningKeepsOnlyWhatsOnScreen() async throws {
        let dir = try jpegFolder(count: 6)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photos = try await Indexer.index(dir, using: LocalFileSystem()).photos
        let fs = GatedFileSystem()
        fs.open()
        let model = ViewerModel(folder: dir, photos: photos, startAt: photos[2].id, fs: fs, screenPixels: 400)
        try await settle(model)
        let full = model.cachedBytes
        let one = try #require(model.image).bytesPerRow * 80
        #expect(full > 2 * one, "the photo and both neighbours are held")

        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(model.cachedBytes == one, "only the shown image is left")
        #expect(model.image?.width == 102 && model.problem == nil, "the photo stays on screen")
        let read = fs.names.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(fs.names.count == read, "nothing is read again while it sits there")

        // The next step reads what it needs again.
        model.go(by: 1)
        try await settle(model)
        #expect(model.image?.width == 103)
        #expect(fs.names.count > read)
        model.close()
    }
}
