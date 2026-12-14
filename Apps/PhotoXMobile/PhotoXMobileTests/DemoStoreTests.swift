import Foundation
import Testing
@testable import PhotoXMobile

/// Only a demo run's own copy is ever deleted.
struct DemoStoreTests {
    @Test func onlyARunsCopyIsASession() {
        let run = DemoStore.sessions.appending(path: "6A1B2C3D-0000-4000-8000-000000000001", directoryHint: .isDirectory)
        #expect(DemoStore.isSession(run))
        #expect(!DemoStore.isSession(DemoStore.sessions), "the folder of runs isn't one")
        #expect(!DemoStore.isSession(run.appending(path: "DSC00101.JPG")))
        #expect(!DemoStore.isSession(DemoStore.cache), "the generated shoot isn't one")
        #expect(!DemoStore.isSession(URL(filePath: "/private/var/mobile/Library/LiveFiles/card/DCIM/100MSDCF")))
        #expect(!DemoStore.isSession(DemoStore.sessions.appending(path: "../PhotoXDemo-elsewhere/x")))
    }

    @Test func removeLeavesAnythingElseAlone() throws {
        let other = FileManager.default.temporaryDirectory.appending(path: "DemoStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        DemoStore.remove(other)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func theDemoFixtureIsParsed() {
        #expect(TestLaunch.parse(["app", "-PhotoXFixture", "demo"]).fixture == .demo)
    }
}
