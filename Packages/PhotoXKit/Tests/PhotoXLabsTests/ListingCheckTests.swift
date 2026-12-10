import Foundation
import PhotoXFiles
@testable import PhotoXLabs
import Testing

struct ListingCheckTests {
    typealias E = ListingCheck.Entry

    static func pairs(_ stems: ClosedRange<Int>, id: Int = 100) -> [E] {
        stems.flatMap { i in
            let s = String(format: "DSC%05d", i)
            return [E(name: s + ".ARW", fileID: UInt64(id + 2 * i)), E(name: s + ".JPG", fileID: UInt64(id + 2 * i + 1))]
        }
    }

    @Test func agreeingListings() {
        let all = Self.pairs(1 ... 5) + [E(name: "DSC00001.xmp", fileID: 999)]
        let r = ListingCheck.analyze([all, all, all], fileManager: all.map(\.name)) { _ in nil }
        #expect(r.passCounts == [11, 11, 11] && r.fileManagerCount == 11)
        #expect(r.allNames == 11 && r.raws == 5 && r.compressed == 5 && r.sidecars == 1 && r.others == 0)
        #expect(r.missingFromSomePass == 0 && r.onlyFileManager == 0 && r.sharedFileIDs == 0 && r.zeroFileIDs == 0)
        #expect(r.loneRAWs == 0 && r.loneCompressed == 0 && r.probed == 0)
        #expect(!r.suspicious)
        #expect(r.text.hasSuffix("The listings agree."))
    }

    /// The tester's case: JPGs that some listing drops, and that answer
    /// when asked for by name.
    @Test func aListingThatDropsJPGs() {
        let all = Self.pairs(1 ... 6)
        let dropped = all.filter { $0.name != "DSC00002.JPG" && $0.name != "DSC00005.JPG" }
        let r = ListingCheck.analyze([dropped, all.filter { $0.name != "DSC00005.JPG" }, dropped],
                                     fileManager: dropped.map(\.name)) { $0 == "DSC00005.JPG" || $0 == "DSC00002.JPG" ? 0 : nil }
        #expect(r.passCounts == [10, 11, 10])
        #expect(r.missingFromSomePass == 1, "DSC00002.JPG came back once")
        #expect(r.loneRAWs == 1 && r.probed == 1 && r.foundUnlisted == 1, "DSC00005.JPG was never listed but is there")
        #expect(r.zeroFileIDs == 1, "the share gave it file ID 0, which readdir skips")
        #expect(r.suspicious)
        #expect(r.text.contains("Of 1 lone ARWs, 1 have a HIF/JPG that no listing showed"))
        #expect(r.text.contains("files readdir missed with ID 0: 1"))
    }

    @Test func sharedFileIDsAndFilesOnlyFileManagerLists() {
        let r = ListingCheck.analyze([[E(name: "A.ARW", fileID: 7), E(name: "A.JPG", fileID: 7), E(name: "B.ARW", fileID: 9)]],
                                     fileManager: nil) { _ in nil }
        #expect(r.sharedFileIDs == 2 && r.zeroFileIDs == 0 && r.fileManagerCount == nil)
        #expect(r.loneRAWs == 1 && r.probed == 1 && r.foundUnlisted == 0)
        #expect(r.text.contains("FileManager: failed"))

        // readdir skips file ID 0; FileManager lists it.
        let pass = [E(name: "C.ARW", fileID: 3)]
        let z = ListingCheck.analyze([pass, pass], fileManager: ["C.ARW", "C.JPG"]) { $0 == "C.JPG" ? 0 : 3 }
        #expect(z.onlyFileManager == 1 && z.zeroFileIDs == 1 && z.loneRAWs == 0 && z.suspicious)
    }

    @Test func aNameListedTwice() {
        let pass = [E(name: "A.ARW", fileID: 1), E(name: "A.JPG", fileID: 2), E(name: "A.JPG", fileID: 2)]
        let r = ListingCheck.analyze([pass], fileManager: ["A.ARW", "A.JPG"]) { _ in 1 }
        #expect(r.duplicates == 1 && r.suspicious && r.text.contains("Listed twice in one readdir pass: 1"))
    }

    @Test func probesAtMostTheLimit() {
        let raws = (1 ... ListingCheck.probeLimit + 20).map { E(name: String(format: "DSC%05d.ARW", $0), fileID: UInt64($0)) }
        var asked = 0
        let r = ListingCheck.analyze([raws], fileManager: raws.map(\.name)) { _ in asked += 1; return nil }
        #expect(r.loneRAWs == ListingCheck.probeLimit + 20 && r.probed == ListingCheck.probeLimit)
        #expect(asked == ListingCheck.probeLimit * ListingCheck.probeExtensions.count)
    }

    /// The real calls on a scratch folder in the temp directory.
    @Test func runsOnARealFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "photox-listing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["DSC00001.ARW", "DSC00001.JPG", "DSC00002.ARW", ".hidden", "notes.txt"] {
            try Data([1]).write(to: folder.appending(path: name))
        }
        let r = try ListingCheck.run(folder).get()
        #expect(r.passCounts == [4, 4, 4] && r.fileManagerCount == 4)
        #expect(r.loneRAWs == 1 && r.probed == 1 && r.foundUnlisted == 0 && r.others == 1)
        #expect(r.zeroFileIDs == 0 && r.sharedFileIDs == 0)
        #expect(!r.suspicious)
        #expect(throws: FileSystemError.self) { try ListingCheck.run(folder.appending(path: "missing")).get() }
    }
}
