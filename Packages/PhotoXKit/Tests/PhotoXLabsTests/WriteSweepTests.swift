import Foundation
import PhotoXFiles
import Testing
@testable import PhotoXLabs

/// The write comparison on an empty scratch folder in the system temp
/// directory: every way writes, reads back the same, and leaves nothing.
struct WriteSweepTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-writes-\(UUID().uuidString)/scratch")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func everyWayWritesSideBySideAndLeavesNothing() throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let files = LocalTransferRoute(photoFolder: scratch, scratch: scratch)
        let other = LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: "Other", key: "other")
        let ways = [WriteSweep.Way(label: "Files", route: files), WriteSweep.Way(label: "Files again", route: files),
                    WriteSweep.Way(label: "Other", route: other)]
        let store = TransferRecordStore(url: nil)
        let result = WriteSweep.run(ways, fileSizes: [300_000, 1_200_000], rounds: 2, store: store, cancelled: { false })
        #expect(result.rows.map(\.label) == ["Files", "Files again", "Other"])
        for row in result.rows {
            #expect(row.writeMBps.count == 2 && row.writeMBps.allSatisfy { $0 > 0 } && row.sameBytes && row.errors.isEmpty, "\(row.label)")
        }
        #expect(result.leftBehind.isEmpty && result.foreign.isEmpty && result.errors.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(store.load() == nil)
        let text = WriteSweep.text(result, header: [("Device", "iPhone19,4")])
        #expect(text.contains("Files again") && text.contains("Same bytes"))
    }

    @Test func anUnfinishedEarlierRunIsNeverWrittenOver() throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        var earlier = TransferRecord(run: "abcd1234", started: Date())
        earlier.made["files"] = ["photox-bench-abcd1234-files"]
        try store.save(earlier)
        let files = LocalTransferRoute(photoFolder: scratch, scratch: scratch)
        let result = WriteSweep.run([WriteSweep.Way(label: "Files", route: files)], fileSizes: [100_000], rounds: 1,
                                    store: store, cancelled: { false })
        #expect(result.refused != nil && result.rows[0].writeMBps.isEmpty)
        #expect(store.load() == earlier)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    @Test func somethingElseInTheRunFolderIsLeftAndReported() throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let files = LocalTransferRoute(photoFolder: scratch, scratch: scratch)
        // A route that drops a stranger into its folder once it exists.
        final class Planting: TransferRoute, @unchecked Sendable {
            let base: LocalTransferRoute, scratch: URL
            init(_ base: LocalTransferRoute, _ scratch: URL) { self.base = base; self.scratch = scratch }
            var label: String { base.label }
            var key: String { base.key }
            var photos: any FileSystem { base.photos }
            var photoFolder: URL { base.photoFolder }
            func makeFolder(_ path: String) throws {
                try base.makeFolder(path)
                if path.hasSuffix("/w1") { try Data("x".utf8).write(to: scratch.appending(path: path + "/stranger.txt")) }
            }
            func names(inScratch path: String) throws -> [String] { try base.names(inScratch: path) }
            func export(_ data: Data, as name: String, in folder: String, run: String) throws -> TransferExportSteps {
                try base.export(data, as: name, in: folder, run: run)
            }
            func read(scratch path: String) throws -> Data { try base.read(scratch: path) }
            func removeFile(_ path: String) throws { try base.removeFile(path) }
            func removeFolder(_ path: String) throws { try base.removeFolder(path) }
        }
        let store = TransferRecordStore(url: nil)
        let result = WriteSweep.run([WriteSweep.Way(label: "Files", route: Planting(files, scratch))], fileSizes: [100_000],
                                    rounds: 1, store: store, cancelled: { false })
        #expect(result.rows[0].sameBytes)
        #expect(result.foreign.contains { $0.hasSuffix("stranger.txt") })
        // The stranger stays; the folders holding it stay recorded.
        let top = try #require(FileManager.default.contentsOfDirectory(atPath: scratch.path).first)
        #expect(FileManager.default.fileExists(atPath: scratch.appending(path: "\(top)/w1/stranger.txt").path))
        #expect(store.load() != nil)
    }
}
