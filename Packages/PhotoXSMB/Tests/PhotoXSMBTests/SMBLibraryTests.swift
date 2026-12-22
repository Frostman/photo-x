import Testing
import Foundation
@testable import PhotoXSMB

struct SMBLibraryTests {
    @Test func makesAContext() {
        #expect(SMBLibrary.canMakeContext())
    }
}

struct SMBLibraryPinTests {
    /// `SMBLibrary.commit` names the commit actually built in.
    @Test func theCommitMatchesTheFetchedSources() throws {
        let stamp = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/CSMB2/vendor/.commit")
        let fetched = try String(contentsOf: stamp, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(fetched == SMBLibrary.commit)
    }
}
