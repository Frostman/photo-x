import Foundation
import PhotoXDemo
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
        // A device's runs folder: /private/var and /var are one place, and
        // the folder of runs exists while a new run's doesn't yet.
        try? FileManager.default.createDirectory(at: DemoStore.sessions, withIntermediateDirectories: true)
        let path = DemoShoot.canonicalPath(DemoStore.sessions)
        for spelling in [path, "/private" + path] where path.hasPrefix("/var/") || spelling == path {
            #expect(DemoStore.isSession(URL(filePath: spelling + "/6A1B2C3D-0000-4000-8000-000000000002", directoryHint: .isDirectory)), "\(spelling)")
        }
        #expect(DemoStore.isSession(DemoStore.newSessionURL()), "a new run's folder, not made yet")
        #expect(!DemoStore.isSession(DemoStore.sessions.appending(path: ".")), "the runs folder itself")
        #expect(!DemoStore.isSession(DemoStore.sessions.appending(path: "x/..")), "the runs folder itself")
        #expect(!DemoStore.isSession(DemoStore.sessions.appending(path: ".building-x")))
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
