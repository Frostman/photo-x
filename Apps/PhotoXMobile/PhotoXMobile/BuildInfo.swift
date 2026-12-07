import Foundation

/// Version strings from Info.plist (git-derived at build time).
enum BuildInfo {
    static var version: String { string("CFBundleShortVersionString") ?? "?" }
    static var build: String { string("CFBundleVersion") ?? "?" }
    /// `v0.<commit-count>.0-<sha9>`.
    static var gitDescribe: String { string("GitDescribe") ?? "?" }

    static var label: String { "\(version) (\(build)) · \(gitDescribe)" }

    private static func string(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
