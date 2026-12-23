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
    /// library's folder has PhotoX's patches applied (its README's last line
    /// is `Build: <commit>+<patches' digest>`) exactly when it lists some.
    @Test func theCommitMatchesTheLibrarysFolder() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let readme = package.appending(path: "Sources/CSMB2/libsmb2/README.PhotoX.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        let built = try #require(text.split(separator: "\n").last { $0.hasPrefix("Build: ") }).dropFirst("Build: ".count)
        let parts = built.split(separator: "+").map(String.init)
        #expect(parts.first == SMBLibrary.commit)
        #expect((parts.count == 2) == !SMBLibrary.patches.isEmpty)
        // One description per patch file.
        let folder = package.appending(path: "patches")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".patch") }
        #expect(files.count == SMBLibrary.patches.count, "\(files)")
        #expect(parts.count == 2 && parts[1] == SMBLibrary.patchDigest, "the digest shown is the one built")
    }

    /// Every holder and year in a copyright line of the library's files
    /// (sources and headers) is in the notice the app
    /// shows, and NOTICE says the same. A copyright line the test can't read
    /// fails it, so a new form isn't skipped quietly.
    @Test func theNoticeNamesEveryCopyrightHolderAndYear() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fm = FileManager.default
        var files: [URL] = []
        for folder in ["lib", "include", "include/smb2", "include/apple"].map({ "Sources/CSMB2/libsmb2/" + $0 }) {
            let url = package.appending(path: folder)
            files += try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { ["c", "h"].contains($0.pathExtension) }
        }
        #expect(files.count > 50)
        // "Copyright (C) 2016 by Name <mail>", "Copyright 2025 Name".
        let line = /Copyright\s+(?:\(C\)\s+)?([0-9][0-9 ,\-]*?)\s+(?:by\s+)?([A-Z][^<\n]*?)\s*(?:<|$)/
        // Licence wording and the notices kept in libsmb2-notices.txt.
        let elsewhere = ["RSA Data Security", "Primary Data Inc.", "no copyright is claimed", "above copyright notice",
                         "COPYRIGHT HOLDERS"]
        var found: [String: Set<Int>] = [:]
        var primaryData = false
        for file in files {
            for text in String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\n")
            where text.lowercased().contains("copyright") {
                if text.contains("Primary Data Inc.") { primaryData = true }
                if elsewhere.contains(where: { text.contains($0) }) { continue }
                if let match = text.firstMatch(of: line) {
                    found[String(match.2).trimmingCharacters(in: .whitespaces), default: []].formUnion(Self.years(String(match.1)))
                } else {
                    Issue.record("a copyright line the test can't read, in \(file.lastPathComponent): \(text)")
                }
            }
        }
        #expect(found.count >= 3, "\(found)")
        #expect(primaryData)
        for (holder, years) in found {
            guard let shown = SMBLibrary.copyright.first(where: { $0.hasSuffix(" " + holder) }) else {
                Issue.record("\(holder) isn't in the notice")
                continue
            }
            #expect(years.isSubset(of: Self.years(shown)), "\(holder): \(years.sorted()) vs \(shown)")
        }
        #expect(SMBLibrary.copyright.contains("Portions of this code are copyright 2017 to Primary Data Inc."))
        // NOTICE (ASCII dashes) carries the same lines.
        let notice = try String(contentsOf: package.appending(path: "../../NOTICE"), encoding: .utf8)
        for shown in SMBLibrary.copyright {
            #expect(notice.contains(shown.replacingOccurrences(of: "–", with: "-")), "NOTICE: \(shown)")
        }
    }

    /// "2016–2020, 2025" → 2016…2020, 2025.
    static func years(_ text: String) -> Set<Int> {
        var years = Set<Int>()
        for match in text.matches(of: /([0-9]{4})(?:\s*[–-]\s*([0-9]{4}))?/) {
            let from = Int(match.1)!, to = match.2.flatMap { Int($0) } ?? from
            years.formUnion(from ... max(from, to))
        }
        return years
    }
}
