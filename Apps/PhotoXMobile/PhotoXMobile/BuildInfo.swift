import Foundation

/// Version strings from Info.plist (git-derived at build time).
enum BuildInfo {
    static var version: String { string("CFBundleShortVersionString") ?? "?" }
    static var build: String { string("CFBundleVersion") ?? "?" }
    /// `v0.<commit-count>.0-<sha9>`.
    static var gitDescribe: String { string("GitDescribe") ?? "?" }

    /// `v0.<commit-count>.0` alone (the start screen's footer).
    static var shortDescribe: String { short(gitDescribe) }

    static var label: String { "\(version) (\(build)) · \(gitDescribe)" }

    /// "v0.732.0-09527d2a2-dirty" → "v0.732.0".
    static func short(_ describe: String) -> String {
        describe.split(separator: "-").first.map(String.init) ?? describe
    }

    private static func string(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
