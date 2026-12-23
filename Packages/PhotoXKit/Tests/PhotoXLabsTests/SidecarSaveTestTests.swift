import Foundation
import PhotoXFiles
import PhotoXSidecar
import Testing
@testable import PhotoXLabs

/// The sidecar save test on an empty scratch folder in the system temp
/// directory, through the app's own local sidecar writing: every save
/// lands, both checks pass, and nothing is left.
struct SidecarSaveTestTests {
    private final class Host: SidecarQueueHost {
        func beginAccess(to folder: URL) {}
        func endAccess(to folder: URL) {}
        func beginBackgroundWork() {}
        func endBackgroundWork() {}
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "photox-saves-\(UUID().uuidString)/scratch")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func way(_ scratch: URL, label: String = "Files", key: String = "files") -> SidecarSaveTest.Way {
        SidecarSaveTest.Way(label: label, route: LocalTransferRoute(photoFolder: scratch, scratch: scratch, label: label, key: key),
                            fs: LocalFileSystem(), url: { scratch.appending(path: $0) }, host: Host())
    }

    @Test func everySaveLandsBothChecksPassAndNothingIsLeft() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch), way(scratch, label: "Other", key: "other")], photos: 3, rounds: 2,
                                               store: store, cancelled: { false })
        for row in result.rows {
            #expect(row.asked == 6 && row.saved == 6 && row.settleMs.count == 6 && row.wrongOnDisk == 0, "\(row)")
            #expect(row.leftoverHandled == true && row.conflictHandled == true, "\(row.errors)")
        }
        #expect(result.passed)
        #expect(result.leftBehind.isEmpty && result.foreign.isEmpty && result.errors.isEmpty, "\(result)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
        #expect(store.load() == nil)
        let text = SidecarSaveTest.text(result, header: [("Device", "iPhone19,4")])
        #expect(text.contains("every save landed") && text.contains("Other"))
    }

    @Test func keepSavingSavesUntilTheTimeIsUp() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch)], photos: 2, minutes: 0.1, store: store, cancelled: { false })
        let row = try #require(result.rows.first)
        // Past the first cycle (2 photos): the 3rd save on is still a change.
        #expect(row.asked >= 3 && row.saved == row.asked && row.wrongOnDisk == 0 && row.unsettled == 0, "\(row)")
        #expect(row.leftoverHandled == nil && row.settleMs.count == row.asked)
        #expect(result.passed && result.leftBehind.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    @Test func anUnfinishedEarlierRunIsNeverWrittenOver() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let store = TransferRecordStore(url: nil)
        var earlier = TransferRecord(run: "abcd1234", started: Date())
        earlier.made["files"] = ["photox-bench-abcd1234-files"]
        try store.save(earlier)
        let result = await SidecarSaveTest.run([way(scratch)], store: store, cancelled: { false })
        #expect(result.refused != nil && !result.passed)
        #expect(store.load() == earlier)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    /// Every save is a change: each photo's next change differs from its
    /// last, so keep saving keeps writing (5 photos, the app's default).
    @Test func everySaveChangesTheSidecar() {
        for p in 0 ..< 5 {
            for c in 0 ..< 20 {
                let before = SidecarSaveTest.intent(cycle: c, photo: p).applied(to: .empty)
                let after = SidecarSaveTest.intent(cycle: c + 1, photo: p).applied(to: before)
                #expect(after != before, "photo \(p), cycle \(c)")
            }
        }
        #expect(SidecarSaveTest.otherRating(than: "2") != "2" && SidecarSaveTest.otherRating(than: nil) == "2")
    }

    /// A way that couldn't make its folder didn't run: never a pass.
    @Test func aWayThatDidntRunIsNotAPass() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.deletingLastPathComponent()) }
        let missing = scratch.appending(path: "not-there")
        let broken = SidecarSaveTest.Way(label: "Broken", route: LocalTransferRoute(photoFolder: missing, scratch: missing, label: "Broken", key: "broken"),
                                         fs: LocalFileSystem(), url: { missing.appending(path: $0) }, host: Host())
        let store = TransferRecordStore(url: nil)
        let result = await SidecarSaveTest.run([way(scratch), broken], photos: 2, rounds: 1, store: store, cancelled: { false })
        #expect(result.rows[0].setUp && !result.rows[1].setUp && result.rows[1].asked == 0)
        #expect(!result.passed)
        #expect(SidecarSaveTest.text(result, header: []).contains("didn't run"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty && store.load() == nil)
    }

    /// The clean-up treats the test's own sidecar temp files as files.
    @Test func sidecarTempFilesAreFiles() {
        #expect(TransferBenchmark.isFile("photox-bench-abcd1234-direct/.bench-1.xmp.photox-next"))
        #expect(TransferBenchmark.isFile("photox-bench-abcd1234-direct/bench-1.xmp"))
        #expect(!TransferBenchmark.isFile("photox-bench-abcd1234-direct/.other.xmp.photox-next"))
        #expect(!TransferBenchmark.isFile("photox-bench-abcd1234-direct/w1"))
    }
}
