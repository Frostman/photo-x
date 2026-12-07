import Foundation
import PhotoXFiles
import PhotoXModel
import Testing
@testable import PhotoXSidecar

/// The sidecar reader and editor on every sidecar in the repo's local
/// `sample/` shoot, against exiftool's values (`just kit-golden`). Edits
/// happen in memory only; nothing is written. Skipped, with the reason,
/// when `sample/` or the golden file is absent.
struct SidecarGoldenTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let sample = repo.appending(path: "sample")
    static let goldenURL = repo.appending(path: "build/kit/golden/metadata.json")
    static let available = FileManager.default.fileExists(atPath: goldenURL.path)
        && FileManager.default.fileExists(atPath: sample.path)

    /// name → (rating as exiftool prints it, label)
    static func golden() throws -> [String: (rating: Double?, label: String?)] {
        let data = try Data(contentsOf: goldenURL)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sidecars = try #require(json["sidecars"] as? [String: [String: Any]],
                                    "golden file has no sidecars; run: just kit-golden")
        return sidecars.mapValues { tags in
            ((tags["XMP-xmp:Rating"] as? NSNumber)?.doubleValue, tags["XMP-xmp:Label"] as? String)
        }
    }

    static func sidecarNames() throws -> [String] {
        try LocalFileSystem().names(in: sample)
            .filter { PhotoFile.Role(fileName: $0) == .sidecar && !$0.hasPrefix(".") }
            .sorted()
    }

    @Test(.enabled(if: available, "needs sample/ and build/kit/golden/metadata.json (just kit-golden)"))
    func readerMatchesExiftool() throws {
        let golden = try Self.golden()
        let names = try Self.sidecarNames()
        #expect(Set(names) == Set(golden.keys), "golden file is stale; run: just kit-golden")
        #expect(names.count >= 30)
        let fs = LocalFileSystem()
        for name in names {
            let url = Self.sample.appending(path: name)
            let data = try fs.read(url, offset: 0, length: SidecarXMP.maxSize + 1)
            let fields = try SidecarEditor.read(data)
            let expected = try #require(golden[name])
            #expect(fields.rating.flatMap(Double.init) == expected.rating, "\(name)")
            #expect(fields.label == expected.label, "\(name)")
        }
    }

    /// Every edit on every real sidecar validates and touches only its fields.
    @Test(.enabled(if: available, "needs sample/ and build/kit/golden/metadata.json (just kit-golden)"))
    func everyEditOnEverySampleSidecar() throws {
        let fs = LocalFileSystem()
        let intents: [SidecarIntent] = [
            .rating(of: Score(isRejected: true)), .rating(of: Score(rating: Rating(5)!)), .rating(of: .none),
            .label(.red), .label(nil), .score(Score(rating: Rating(2)!, label: .yellow)), .score(.none),
        ]
        var writes = 0
        for name in try Self.sidecarNames() {
            let original = try fs.read(Self.sample.appending(path: name), offset: 0, length: SidecarXMP.maxSize + 1)
            let current = try SidecarEditor.read(original)
            for intent in intents {
                let outcome = try SidecarEditor.plan(onDisk: original, expected: current, intent: intent)
                guard case .write(let updated) = outcome else {
                    #expect(outcome == .unchanged, "\(name)")
                    continue
                }
                writes += 1
                #expect(try SidecarEditor.read(updated) == intent.applied(to: current), "\(name)")
                #expect(SidecarEditorTests.strippingEditable(updated) == SidecarEditorTests.strippingEditable(original), "\(name)")
            }
        }
        #expect(writes >= 100)
    }
}
