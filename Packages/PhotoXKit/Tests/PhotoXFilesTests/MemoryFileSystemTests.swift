import Foundation
import Testing
import PhotoXFiles
import PhotoXModel
import PhotoXTestSupport

/// The fake must behave like `LocalFileSystem` where tests rely on it.
struct MemoryFileSystemTests {
    @Test func listsDirectChildrenOnly() throws {
        let fs = MemoryFileSystem()
        fs.add("/card/DCIM/100MSDCF/DSC00001.HIF")
        fs.add("/card/DCIM/100MSDCF/DSC00001.ARW")
        fs.add("/card/DCIM/100MSDCF/sub/x.HIF")
        let names = try fs.names(in: URL(filePath: "/card/DCIM/100MSDCF/"))
        #expect(Set(names) == ["DSC00001.HIF", "DSC00001.ARW", "sub"])
        #expect(fs.counts.listings == 1)
    }

    @Test func readsRangesAndCountsThem() throws {
        let fs = MemoryFileSystem()
        fs.add("/f/a.HIF", data: Data([1, 2, 3, 4, 5]), modificationTimeNanos: 42)
        let url = URL(filePath: "/f/a.HIF")
        #expect(try fs.read(url, offset: 1, length: 2) == Data([2, 3]))
        #expect(try fs.read(url, offset: 3, length: 10) == Data([4, 5]))
        #expect(try fs.read(url, offset: 9, length: 1).isEmpty)
        #expect(try fs.fingerprint(of: url) == FileFingerprint(name: "a.HIF", size: 5, modificationTimeNanos: 42))
        #expect(fs.counts.reads["a.HIF"] == 3)
        #expect(fs.counts.bytesRead["a.HIF"] == 4)
        #expect(fs.counts.attributeLookups == 1)
    }

    @Test func injectedFailuresAreThrown() {
        let fs = MemoryFileSystem()
        fs.add("/f/a.HIF")
        let eio = FileSystemError(.read, name: "a.HIF", code: EIO)
        fs.fail("/f/a.HIF", with: eio)
        #expect(throws: eio) { try fs.read(URL(filePath: "/f/a.HIF"), offset: 0, length: 1) }
    }

    @Test func missingPathsThrowENOENT() {
        let fs = MemoryFileSystem()
        #expect(throws: FileSystemError(.list, name: "none", code: ENOENT)) { try fs.names(in: URL(filePath: "/none")) }
        #expect(throws: FileSystemError(.open, name: "x.HIF", code: ENOENT)) {
            try fs.read(URL(filePath: "/none/x.HIF"), offset: 0, length: 1)
        }
    }
}
