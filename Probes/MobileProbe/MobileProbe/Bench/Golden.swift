import Foundation

/// Expected values for the `sample/` shoot, produced on the Mac by
/// `just probe-golden` (exiftool, read-only) and bundled into the app.
/// Matching is by file name, so the folder under test must hold a copy
/// of the same sample.
struct Golden: Sendable {
    let exiftoolVersion: String
    /// File name (e.g. `DSC04176.HIF`) → tag → raw value (NSNumber/String).
    let metadata: [String: [String: GoldenValue]]
    /// Stem → (rating, label).
    let xmp: [String: (rating: Int?, label: String?)]

    /// Sendable wrapper around a JSON scalar.
    struct GoldenValue: @unchecked Sendable {
        let raw: Any
    }

    static func loadBundled() -> Golden? {
        Bundle.main.url(forResource: "golden", withExtension: "json").flatMap(load(from:))
    }

    static func load(from url: URL) -> Golden? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var meta: [String: [String: GoldenValue]] = [:]
        for (file, tags) in root["metadata"] as? [String: [String: Any]] ?? [:] {
            meta[file] = tags.mapValues { GoldenValue(raw: $0) }
        }
        var xmp: [String: (Int?, String?)] = [:]
        for (stem, v) in root["xmp"] as? [String: [String: Any]] ?? [:] {
            xmp[stem] = ((v["rating"] as? NSNumber)?.intValue, v["label"] as? String)
        }
        // `just probe-gen` writes a stub when the real data is absent so the
        // project still builds; treat it as missing.
        guard !meta.isEmpty else { return nil }
        return Golden(exiftoolVersion: root["exiftool"] as? String ?? "?", metadata: meta, xmp: xmp)
    }
}

/// Running tally of native-parser values vs golden.
struct MetadataComparison: Sendable {
    var filesCompared = 0
    var filesWithoutGolden = 0
    var valuesChecked = 0
    var mismatchesByTag: [String: Int] = [:]
    /// Golden tags the parser never produces (expected: QuickTime:Rotation).
    var notProduced: Set<String> = []

    mutating func compare(file: String, parsed: [String: MetaValue], golden: Golden?) {
        guard let expected = golden?.metadata[file] else {
            filesWithoutGolden += 1
            return
        }
        filesCompared += 1
        for (tag, g) in expected {
            guard let mine = parsed[tag] else {
                if tag == "QuickTime:Rotation" { notProduced.insert(tag); continue }
                valuesChecked += 1
                mismatchesByTag[tag, default: 0] += 1
                continue
            }
            valuesChecked += 1
            if !mine.matches(golden: g.raw) { mismatchesByTag[tag, default: 0] += 1 }
        }
        // Values the parser produced that exiftool didn't report.
        for tag in parsed.keys where expected[tag] == nil {
            mismatchesByTag["extra:" + tag, default: 0] += 1
        }
    }

    var mismatches: Int { mismatchesByTag.values.reduce(0, +) }
}
