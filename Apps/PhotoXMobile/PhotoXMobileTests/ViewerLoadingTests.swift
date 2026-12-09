import Foundation
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Synchronization
import Testing
@testable import PhotoXMobile

/// A held arrow moves faster than photos load: the viewer must not queue
/// reads for every photo it passes, only for where it lands.
@MainActor
struct ViewerLoadingTests {
    /// Reads wait until `open()`; counts them and how many ran at once.
    final class GatedFileSystem: FileSystem {
        private struct State {
            var open = false
            var running = 0
            var peak = 0
            var names: [String] = []
        }

        private let state = Mutex(State())
        private let base = LocalFileSystem()

        var peak: Int { state.withLock { $0.peak } }
        var names: [String] { state.withLock { $0.names } }

        func open() { state.withLock { $0.open = true } }

        func names(in folder: URL) throws(FileSystemError) -> [String] { try base.names(in: folder) }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint { try base.fingerprint(of: file) }

        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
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
}
