import Foundation
import PhotoXExport
import PhotoXFiles
import PhotoXIndexing
import PhotoXModel
import Testing
@testable import PhotoXMobile

/// The Export page's model, on real scratch folders in the temp directory:
/// a "card" with the photos and a target folder.
@MainActor
struct ExportModelTests {
    final class Folders {
        let root = FileManager.default.temporaryDirectory.appending(path: "ExportModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        var source: URL { root.appending(path: "100MSDCF", directoryHint: .isDirectory) }
        var target: URL { root.appending(path: "Picks", directoryHint: .isDirectory) }

        init() throws {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ name: String, _ bytes: Int, seed: UInt8 = 1, in folder: URL? = nil) throws {
            let data = Data((0 ..< bytes).map { UInt8(truncatingIfNeeded: $0 &* 7) &+ seed })
            try data.write(to: (folder ?? source).appending(path: name))
        }

        func contents(_ name: String, in folder: URL? = nil) -> Data? {
            try? Data(contentsOf: (folder ?? target).appending(path: name))
        }
    }

    func model(_ f: Folders) async throws -> ExportModel {
        let index = try await Indexer.index(f.source, using: LocalFileSystem())
        let fs = LocalFileSystem()
        let model = ExportModel(folder: f.source, photos: index.photos, filter: PhotoFilter(), scores: [:], unsaved: [], saving: false,
                                read: fs, write: fs, photosLibrary: FakePhotos.shared, photosAlbums: FakePhotos.shared,
                                record: PhotosRecord(url: f.root.appending(path: "photos.log")))
        try await until { model.sidecars != nil }
        return model
    }

    func until(_ done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else { throw Timeout() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    struct Timeout: Error {}

    /// A sidecar saved again while the confirm alert is up differs from
    /// the copy in the target now, but the alert didn't show it: Export
    /// keeps it, and Replace goes over only the files the alert showed.
    @Test func theConfirmAlertNeverReplacesWhatItDidntShow() async throws {
        for replacing in [false, true] {
            let f = try Folders()
            try f.write("DSC00001.HIF", 100)
            try f.write("DSC00001.xmp", 50, seed: 2)
            try f.write("DSC00002.HIF", 100, seed: 4)
            // Exported before: the target has them all, identical.
            let first = try await model(f)
            first.choose(f.target)
            try await until { first.check != nil }
            #expect(!first.needsConfirmation)
            first.start(.keep)
            try await until { first.isDone }
            first.close()
            // With Replace: another DSC00002.HIF is there now.
            if replacing { try f.write("DSC00002.HIF", 90, seed: 9, in: f.target) }

            let model = try await model(f)
            model.choose(f.target)
            try await until { model.check != nil }
            #expect(model.check?.differing.count == (replacing ? 1 : 0) && model.needsConfirmation)
            let before = f.contents("DSC00001.xmp")

            // The alert opens, and a score lands while it's up.
            model.askToConfirm()
            try f.write("DSC00001.xmp", 60, seed: 3)
            model.scoresChanged(scores: [:], unsaved: [], saving: false)
            try await until { model.sidecars != nil && model.check?.differingNames.contains("dsc00001.xmp") == true }
            #expect(model.confirming?.differing.count == (replacing ? 1 : 0), "the alert shows what it showed")

            model.start(.replace)   // "Export", or "Replace it"
            try await until { model.isDone }
            #expect(f.contents("DSC00001.xmp") == before, "kept: the alert didn't offer to replace it")
            #expect(f.contents("DSC00002.HIF") == f.contents("DSC00002.HIF", in: f.source) || !replacing)
            if case .copied(let outcome) = model.run {
                #expect(outcome.failure == nil && outcome.skipped == ["DSC00001.xmp"])
            }
            model.close()
        }
    }
}
