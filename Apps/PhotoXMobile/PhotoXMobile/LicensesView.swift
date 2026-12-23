import PhotoXSMB
import SwiftUI

/// Open-source licences (the end of Settings, and the end of the version's
/// About sheet): PhotoX's own licence and source for this build, and
/// libsmb2's notice as LGPL-2.1 asks (copyright lines, the licence text,
/// PhotoX's changes, where this exact source is, and the right to rebuild
/// with a modified copy). Everything shown is in the app: it works offline.
struct LicensesView: View {
    var body: some View {
        List {
            Section {
                Text("PhotoX’s own code is licensed to you under the Apache License 2.0. You may modify PhotoX and libsmb2 for your own use and reverse engineer the app to debug your modifications; nothing in PhotoX’s terms restricts that.")
                Link(destination: Licenses.photoXSource) {
                    Label(Licenses.commit.map { "PhotoX’s source for this build (\($0))" } ?? "PhotoX’s source", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint("Opens in Safari")
                .accessibilityIdentifier("licenses.photoxSource")
                NavigationLink("Apache License 2.0") { LicenseText(title: "Apache License 2.0", resource: "LICENSE", ext: nil) }
                    .accessibilityIdentifier("licenses.apache")
            } header: {
                Text("PhotoX")
            }

            Section {
                Text("PhotoX uses libsmb2, an SMB client library, for its own connections to servers. libsmb2 and its use are covered by the GNU Lesser General Public License, version 2.1 (the library is offered under version 2.1 or, at your option, any later version; PhotoX uses it under version 2.1).")
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SMBLibrary.copyright, id: \.self) { Text($0) }
                }
                .font(.footnote)
                .accessibilityIdentifier("licenses.libsmb2.copyright")
                Text("This library is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Lesser General Public License for more details.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("This is a modified version of libsmb2: upstream commit \(SMBLibrary.commit), with PhotoX’s changes: \(SMBLibrary.patches.joined(separator: "; ")). Each changed file says so at its top, and the changes are under the same licence as the library. Library build: \(String(SMBLibrary.commit.prefix(9)))+\(SMBLibrary.patchDigest).")
                    .font(.footnote)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("licenses.libsmb2.modified")
                Link(destination: URL(string: "\(SMBLibrary.upstream)/tree/\(SMBLibrary.commit)")!) {
                    Label("libsmb2 at that commit", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint("Opens in Safari")
                Link(destination: Licenses.photoXSource.appending(path: "Packages/PhotoXSMB/patches")) {
                    Label(Licenses.commit == nil ? "PhotoX’s changes" : "PhotoX’s changes, for this build", systemImage: "arrow.up.right.square")
                }
                .accessibilityHint("Opens in Safari")
                Text("To use a modified libsmb2: get PhotoX’s source at this build’s commit and follow “Build the iPhone and iPad app” in its README (just bootstrap, then just mobile-gen: they fetch this exact libsmb2, apply the changes above and make the Xcode project), edit the library, set your own team and bundle ID, and build and install the app with Xcode.")
                    .font(.footnote)
                NavigationLink("GNU LGPL 2.1") { LicenseText(title: "GNU LGPL 2.1", resource: "libsmb2-LGPL-2.1", ext: "txt") }
                    .accessibilityIdentifier("licenses.lgpl")
                NavigationLink("Other code in libsmb2") { LicenseText(title: "Other code in libsmb2", resource: "libsmb2-notices", ext: "txt") }
                    .accessibilityIdentifier("licenses.notices")
            } header: {
                Text("libsmb2")
            } footer: {
                Text("Includes the “RSA Data Security, Inc. MD4 Message-Digest Algorithm” and code from RFC 4634 (SHA and HMAC-SHA) and RFC 2104 (HMAC): see Other code in libsmb2.")
            }
        }
        .navigationTitle("Open-Source Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A licence text bundled with the app, selectable.
struct LicenseText: View {
    let title: String
    let resource: String
    let ext: String?

    var body: some View {
        ScrollView {
            // A paragraph each (VoiceOver moves by paragraph; the text's own
            // line breaks inside a paragraph are joined so it wraps to fit).
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(Self.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .accessibilityIdentifier("licenses.text")
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Blank-line separated paragraphs, each on one line (rules of dashes
    /// and indented lists keep their breaks).
    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").map { block in
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let keep = lines.contains { $0.hasPrefix("---") || $0.hasPrefix("- ") || $0.hasPrefix("  ") && $0.trimmingCharacters(in: .whitespaces).first.map { "0123456789(-•".contains($0) } == true }
            return keep ? block : lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        }
        .map { $0.trimmingCharacters(in: .newlines) }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var text: String {
        guard let url = Bundle.main.url(forResource: resource, withExtension: ext),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "The text is missing from this build." }
        return text
    }
}

enum Licenses {
    static let repository = URL(string: "https://github.com/Frostman/photo-x")!

    /// This build's commit (9 hex digits) from `v0.<count>.0-<sha9>`; nil
    /// for a build with uncommitted changes or a local one.
    static var commit: String? { commit(in: BuildInfo.gitDescribe) }

    static func commit(in describe: String) -> String? {
        let parts = describe.split(separator: "-")
        guard parts.count == 2, parts[1].count == 9, parts[1].allSatisfy(\.isHexDigit) else { return nil }
        return String(parts[1])
    }

    /// PhotoX's source at this build's commit (master when unknown: a
    /// local build or one with uncommitted changes).
    static var photoXSource: URL {
        repository.appending(path: "tree/\(commit ?? "master")")
    }
}
