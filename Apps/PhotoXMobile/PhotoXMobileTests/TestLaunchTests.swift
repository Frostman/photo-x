import Foundation
import Testing
import PhotoXFiles
import PhotoXModel
@testable import PhotoXMobile

struct TestLaunchTests {
    @Test func parsesFixtureAndUITestFlags() {
        let o = TestLaunch.parse(["app", "-PhotoXUITest", "YES", "-PhotoXFixture", "synthetic:12"])
        #expect(o == .init(uiTest: true, fixture: .synthetic(count: 12)))
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "/tmp/shoot"]).fixture == .path("/tmp/shoot"))
    }

    @Test func ignoresMalformedValues() {
        #expect(TestLaunch.parse(["app", "-PhotoXFixture"]) == .init())
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "synthetic:x"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "relative/path"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "synthetic:-1"]).fixture == nil)
        #expect(TestLaunch.parse(["app", "-PhotoXUITest", "NO"]).uiTest == false)
    }

    @Test func syntheticFolderHasTwoFilesPerPhoto() throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 3, folderName: "TestLaunchTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(names == ["DSC00001.ARW", "DSC00001.HIF", "DSC00002.ARW", "DSC00002.HIF", "DSC00003.ARW", "DSC00003.HIF"])
        #expect(dir.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }
}

@MainActor
struct AppModelTests {
    @Test func listsAFolderAndSkipsHiddenFiles() async throws {
        let dir = try TestLaunch.makeSyntheticFolder(count: 2, folderName: "AppModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("._DSC00001.HIF").path, contents: Data())
        let model = AppModel()
        await model.open(dir)
        #expect(model.folder == .listed(name: dir.lastPathComponent, fileCount: 4))
        #expect(TestSnapshot(model).fileCount == 4)
    }

    /// Lists instantly, except the folder named `held`, which waits until
    /// `release()`; lets the tests order a slow listing against newer requests.
    final class HeldFileSystem: FileSystem {
        let held: String
        private let gate = DispatchSemaphore(value: 0)
        init(held: String) { self.held = held }
        func release() { gate.signal() }
        func names(in folder: URL) throws(FileSystemError) -> [String] {
            if folder.lastPathComponent == held { gate.wait() }
            return ["\(folder.lastPathComponent).HIF"]
        }
        func fingerprint(of file: URL) throws(FileSystemError) -> FileFingerprint {
            throw FileSystemError(.attributes, name: file.lastPathComponent, code: ENOTSUP)
        }
        func read(_ file: URL, offset: Int64, length: Int) throws(FileSystemError) -> Data {
            throw FileSystemError(.read, name: file.lastPathComponent, code: ENOTSUP)
        }
    }

    private func waitUntilListing(_ model: AppModel) async {
        for _ in 0 ..< 500 {
            if case .listing = model.folder { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("never started listing")
    }

    @Test func closeDuringListingWins() async {
        let fs = HeldFileSystem(held: "A")
        let model = AppModel(fileSystem: fs)
        let listing = Task { await model.open(URL(filePath: "/x/A")) }
        await waitUntilListing(model)
        model.close()
        fs.release()
        await listing.value
        #expect(model.folder == .none)
    }

    @Test func laterOpenWinsOverAnEarlierSlowerOne() async {
        let fs = HeldFileSystem(held: "A")
        let model = AppModel(fileSystem: fs)
        let first = Task { await model.open(URL(filePath: "/x/A")) }
        await waitUntilListing(model)
        await model.open(URL(filePath: "/x/B"))
        #expect(model.folder == .listed(name: "B", fileCount: 1))
        fs.release()
        await first.value
        #expect(model.folder == .listed(name: "B", fileCount: 1))
    }

    @Test func reportsAMissingFolder() async {
        let model = AppModel()
        await model.open(URL(filePath: "/nonexistent-\(UUID().uuidString)"))
        guard case .failed = model.folder else { Issue.record("expected failure, got \(model.folder)"); return }
    }
}
