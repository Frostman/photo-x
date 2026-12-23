import Foundation
import PhotoXSMB
import Testing
@testable import PhotoXMobile

struct LicensesTests {
    /// The build's commit comes from `v0.<count>.0-<sha9>`; a build with
    /// uncommitted changes or a local one links to the repository.
    @Test func theSourceLinkNamesThisBuildsCommit() {
        #expect(Licenses.commit(in: "v0.726.0-cba133851") == "cba133851")
        #expect(Licenses.commit(in: "v0.726.0-cba133851-dirty") == nil)
        #expect(Licenses.commit(in: "?") == nil)
        #expect(Licenses.commit(in: "v0.726.0-nothex!!!") == nil)
    }

    /// The link to libsmb2 as built points at the folder that holds it in
    /// the repository (with its licence and the build it records).
    @Test func theLibraryLinkPointsAtItsFolder() throws {
        let path = "Packages/PhotoXSMB/Sources/CSMB2/libsmb2"
        #expect(Licenses.librarySource.absoluteString.hasSuffix("/" + path))
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = repo.appending(path: path)
        let readme = try String(contentsOf: folder.appending(path: "README.PhotoX.md"), encoding: .utf8)
        #expect(readme.contains("Build: \(SMBLibrary.commit)+\(SMBLibrary.patchDigest)"))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "COPYING").path))
    }

    /// The texts the page shows are in the app, and say what they should.
    @Test func theLicenceTextsAreBundled() throws {
        func text(_ name: String, _ ext: String?) throws -> String {
            let url = try #require(Bundle.main.url(forResource: name, withExtension: ext), "\(name)")
            return try String(contentsOf: url, encoding: .utf8)
        }
        #expect(try text("LICENSE", nil).contains("Apache License"))
        #expect(try text("libsmb2-LGPL-2.1", "txt").contains("GNU LESSER GENERAL PUBLIC LICENSE"))
        let notices = try text("libsmb2-notices", "txt")
        for phrase in ["RSA Data Security, Inc. MD4 Message-Digest", "derived from the RSA Data", "RFC 4634", "RFC 2104"] {
            #expect(notices.contains(phrase), "\(phrase)")
        }
        #expect(SMBLibrary.copyright.count == 4)
    }
}
