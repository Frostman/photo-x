import CSMB2

/// libsmb2 as built into this framework.
public enum SMBLibrary {
    /// The libsmb2 commit this build uses (Sources/CSMB2/libsmb2, made by
    /// scripts/fetch-libsmb2.sh), with PhotoX's patches on top (`patches`).
    public static let commit = "e6b47fe4bea553aa4297810f67989d9158555b88"
    /// PhotoX's changes to it, in Packages/PhotoXSMB/patches (one per
    /// patch file, in order).
    public static let patches = ["a rename that can replace an existing file", "setting an open file's times",
                                 "reading what a connection negotiated", "trying every address of a name when connecting"]
    /// The patches as built: the first 16 hex digits of the SHA-256 of the
    /// patch files in order (after the commit on the `Build:` line of
    /// Sources/CSMB2/libsmb2/README.PhotoX.md).
    public static let patchDigest = "fc3bbeb9d0aa0f8a"
    public static let upstream = "https://github.com/sahlberg/libsmb2"

    /// The copyright lines of the files compiled in (names and years, from
    /// their headers; a test checks every holder is here).
    public static let copyright = [
        "Copyright (C) 2016–2020, 2025–2026 Ronnie Sahlberg",
        "Copyright (C) 2016, 2018, 2024 Brian Dodge",
        "Copyright (C) 2024 André Guilherme",
        "Portions of this code are copyright 2017 to Primary Data Inc.",
    ]

    /// Whether the library can make (and free) a client context: the
    /// smallest check that it's linked and works.
    public static func canMakeContext() -> Bool {
        guard let context = smb2_init_context() else { return false }
        smb2_destroy_context(context)
        return true
    }
}
