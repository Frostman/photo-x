import Testing
import Foundation
@testable import PhotoXSMB

struct SMBLibraryTests {
    @Test func makesAContext() {
        #expect(SMBLibrary.canMakeContext())
    }
}

struct SMBLibraryPinTests {
    /// `SMBLibrary.commit` names the commit actually built in, and the
    /// fetched sources have PhotoX's patches applied (the stamp is
    /// `<commit>+<patches' digest>`) exactly when it lists some.
    @Test func theCommitMatchesTheFetchedSources() throws {
        let stamp = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/CSMB2/vendor/.commit")
        let fetched = try String(contentsOf: stamp, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = fetched.split(separator: "+").map(String.init)
        #expect(parts.first == SMBLibrary.commit)
        #expect((parts.count == 2) == !SMBLibrary.patches.isEmpty)
    }
}
